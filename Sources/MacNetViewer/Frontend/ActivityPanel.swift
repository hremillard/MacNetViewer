import SwiftUI
import TrafficCore

struct ActivityPanel: View {
    @ObservedObject var monitor: Monitor
    @State private var span = 60

    var body: some View {
        HStack(spacing: 24) {
            VStack(spacing: 13) {
                measurement(down: true)
                Rectangle().fill(Palette.line).frame(height: 1)
                measurement(down: false)
            }
            .frame(width: 208)
            Rectangle().fill(Palette.line).frame(width: 1)
            VStack(spacing: 12) {
                HStack {
                    Text("Network activity").font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Menu {
                        Picker("Time range", selection: $span) {
                            Text("Last 60 seconds").tag(60)
                            Text("Last 5 minutes").tag(300)
                            Text("Last 15 minutes").tag(900)
                        }.pickerStyle(.inline).labelsHidden()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "clock")
                            Text(span == 60 ? "Last 60 seconds" : "Last \(span / 60) minutes")
                            Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                        }.foregroundStyle(Palette.muted).font(.system(size: 12, weight: .medium))
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
                TrafficGraph(history: monitor.history, adapter: monitor.interface, span: span, bits: monitor.bits)
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 19)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .panel()
    }

    private func measurement(down: Bool) -> some View {
        let color = down ? Palette.blue : Palette.teal
        let speed = Speed(down ? monitor.report.rate.down : monitor.report.rate.up, bits: monitor.bits)
        return HStack(spacing: 13) {
            Image(systemName: down ? "arrow.down" : "arrow.up")
                .font(.system(size: 21, weight: .semibold)).foregroundStyle(color)
                .frame(width: 40, height: 40).background(color.opacity(0.10), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(down ? "Download" : "Upload")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.muted)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(speed.value).font(.system(size: 29, weight: .semibold)).monospacedDigit()
                    Text(speed.unit).font(.system(size: 14, weight: .medium)).foregroundStyle(Palette.muted)
                }.lineLimit(1).minimumScaleFactor(0.75)
            }
            Spacer(minLength: 0)
        }
    }
}

struct TrafficGraph: View {
    let history: [HistoryPoint]
    let adapter: String
    let span: Int
    let bits: Bool
    var compact = false
    @State private var hover: CGFloat?

    private struct Sample {
        let age: Double
        let rate: Throughput
    }

    var body: some View {
        let last = history.last?.time ?? 0
        let samples = history.filter { last - $0.time <= Double(span) }.map {
            Sample(age: last - $0.time, rate: $0.rates[adapter] ?? Throughput())
        }
        let highest = max(1, samples.reduce(0.0) { max($0, $1.rate.down, $1.rate.up) })
        let scale = pow(10, floor(log10(highest)))
        let ceiling = max(100, ceil(highest * 1.08 / scale * 2) * scale / 2)
        return HStack(spacing: 9) {
            VStack(spacing: 6) {
                GeometryReader { geometry in
                    let width = geometry.size.width
                    let height = geometry.size.height
                    let cursor = hover.map { Double(1 - $0 / max(width, 1)) * Double(span) }
                    let selected = cursor.flatMap { age in
                        samples.min { abs($0.age - age) < abs($1.age - age) }
                    }
                    Canvas { context, size in
                        for index in 0...4 {
                            let y = size.height * CGFloat(index) / 4
                            var guide = Path()
                            guide.move(to: CGPoint(x: 0, y: y))
                            guide.addLine(to: CGPoint(x: size.width, y: y))
                            context.stroke(guide, with: .color(Palette.line), style: StrokeStyle(
                                lineWidth: 0.8, dash: index == 4 ? [] : [3, 4]))
                        }

                        for down in [true, false] {
                            let color = down ? Palette.blue : Palette.teal
                            let points = samples.map { sample in
                                CGPoint(x: (1 - sample.age / Double(span)) * size.width,
                                        y: size.height * (1 - (down ? sample.rate.down : sample.rate.up) / ceiling))
                            }
                            guard let first = points.first, let end = points.last else { continue }
                            var line = Path()
                            line.move(to: first)
                            var prior = first
                            for point in points.dropFirst() {
                                let mid = (prior.x + point.x) / 2
                                line.addCurve(to: point, control1: CGPoint(x: mid, y: prior.y),
                                              control2: CGPoint(x: mid, y: point.y))
                                prior = point
                            }
                            var area = line
                            area.addLine(to: CGPoint(x: end.x, y: size.height))
                            area.addLine(to: CGPoint(x: first.x, y: size.height))
                            area.closeSubpath()
                            context.fill(area, with: .linearGradient(Gradient(colors: [
                                color.opacity(0.23), color.opacity(0.025)
                            ]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                            context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                            context.fill(Path(ellipseIn: CGRect(x: end.x-2.5, y: end.y-2.5, width: 5, height: 5)),
                                         with: .color(color))
                        }
                    }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case let .active(location): hover = compact ? nil : location.x
                        case .ended: hover = nil
                        }
                    }
                    if let selected, let cursor, abs(selected.age - cursor) < Double(span) / 12 {
                        let x = width * (1 - selected.age / Double(span))
                        Rectangle().fill(Palette.muted.opacity(0.6)).frame(width: 1, height: height)
                            .offset(x: x).allowsHitTesting(false)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(Int(selected.age.rounded())) s ago").foregroundStyle(Palette.muted)
                            Text("↓  " + Speed(selected.rate.down, bits: bits).text).foregroundStyle(Palette.blue)
                            Text("↑  " + Speed(selected.rate.up, bits: bits).text).foregroundStyle(Palette.teal)
                        }
                        .font(.system(size: 11, weight: .medium)).monospacedDigit()
                        .padding(8).frame(width: 111, alignment: .leading).panel(radius: 8)
                        .position(x: x > width - 132 ? x - 68 : x + 68, y: height * 0.5)
                        .allowsHitTesting(false)
                    }
                }
                if !compact {
                    HStack(spacing: 0) {
                        ForEach([4, 3, 2, 1, 0], id: \.self) { i in
                            if i < 4 { Spacer() }
                            let seconds = span * i / 4
                            Text(i == 0 ? "Now" : seconds <= 60 ? "\(seconds)s" :
                                    String(format: "%d:%02d", seconds / 60, seconds % 60))
                        }
                    }
                }
            }
            if !compact {
                VStack(alignment: .trailing, spacing: 0) {
                    Text(Speed(ceiling, bits: bits).text)
                    Spacer()
                    Text(Speed(ceiling / 2, bits: bits).text)
                    Spacer()
                    Text("0")
                }.padding(.bottom, 17).frame(width: 69, alignment: .trailing)
            }
        }.font(.system(size: 11)).foregroundStyle(Palette.muted)
    }
}
