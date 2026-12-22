import SwiftUI
import TrafficCore
import UserNotifications

struct SettingsPanel: View {
    @ObservedObject var monitor: Monitor
    @State private var ports = ""
    @Environment(\.dismiss) private var dismiss
    private var valid: Bool { ReviewRules.parsePorts(ports) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("Monitor settings").font(.system(size: 17, weight: .semibold))
                Spacer()
                Button("Done") { applyPorts(); dismiss() }.keyboardShortcut(.defaultAction).disabled(!valid)
            }
            LabeledContent("Refresh interval") {
                Picker("Refresh interval", selection: $monitor.interval) {
                    ForEach([1, 2, 5], id: \.self) { interval in Text("\(interval) s").tag(interval) }
                }.pickerStyle(.segmented).labelsHidden().frame(width: 165)
            }
            LabeledContent("Bandwidth units") {
                Picker("Bandwidth units", selection: $monitor.bits) {
                    Text("Bytes/s").tag(false)
                    Text("Bits/s").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 165)
            }
            Toggle("Show speeds in menu bar", isOn: $monitor.showMenuBarSpeeds)
            LoginItemToggle()
            Divider()
            Label("Traffic flags", systemImage: "flag.fill").font(.headline).foregroundStyle(Palette.danger)
            NotificationSettings(notifications: monitor.notifications)
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Use built-in port rules", isOn: $monitor.rules.standard)
                Text("Flags remote ports 21, 23, 4444, 6667 and 31337, plus ports 139, 445, 3389 and 5900 with a public peer. Excludes loopback.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            LabeledContent("Public upload per socket") {
                Picker("Public upload per socket", selection: $monitor.rules.uploadMB) {
                    Text("Off").tag(0)
                    ForEach([1, 5, 10, 25, 50, 100], id: \.self) { amount in
                        Text("≥ \(amount) MB/s").tag(amount)
                    }
                }.labelsHidden().frame(width: 116)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Watch additional local or remote ports")
                TextField("e.g. 8080, 8443", text: $ports).textFieldStyle(.roundedBorder).onSubmit { applyPorts() }
                if !valid {
                    Text("Enter port numbers from 1 to 65535, separated by commas.").font(.caption).foregroundStyle(.red)
                }
            }
            Text("Flags are prompts to review a connection. Legitimate traffic can match these rules. Nothing is blocked automatically.")
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        .padding(20).frame(width: 390)
        .onAppear { ports = monitor.portText }
        .onDisappear { applyPorts() }
    }

    private func applyPorts() {
        if let values = ReviewRules.parsePorts(ports), values != monitor.rules.watch { monitor.rules.watch = values }
    }
}

private struct NotificationSettings: View {
    @ObservedObject var notifications: TrafficNotifications

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Toggle("Notify me about suspicious traffic", isOn: $notifications.enabled)
                Spacer()
                if notifications.enabled && notifications.authorization != .denied {
                    Button("Test") { notifications.sendTest() }
                        .controlSize(.small).disabled(notifications.busy)
                        .help("Send a test notification and request permission if needed")
                }
            }
            if notifications.enabled {
                Group {
                    if notifications.authorization == .denied {
                        Text("To allow alerts, open System Settings → Notifications → MacNetViewer.")
                    } else if let error = notifications.error {
                        Text(error).foregroundStyle(Palette.danger)
                    } else if notifications.busy && notifications.authorization == .notDetermined {
                        Text("Waiting for macOS notification permission…")
                    } else if notifications.authorization == .notDetermined {
                        Text("Click Test to allow notifications now, or wait for the first flag.")
                    } else if let date = notifications.lastTestSent {
                        Text("Test notification sent to macOS at \(date, format: .dateTime.hour().minute().second()).")
                    } else {
                        Text("Alerts cover all interfaces, even when the window is closed.")
                    }
                }.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { await notifications.refreshPermission() }
    }
}

struct QuickView: View {
    @ObservedObject var monitor: Monitor
    let openMonitor: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                MacNetViewerIcon(size: 24)
                Text("MacNetViewer").font(.system(size: 15, weight: .semibold))
                StatusLabel(monitor: monitor)
                Spacer()
                PauseButton(monitor: monitor).labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            AdapterMenu(monitor: monitor)
            HStack(spacing: 14) {
                rate(monitor.report.rate.down, down: true)
                rate(monitor.report.rate.up, down: false)
            }
            TrafficGraph(history: monitor.history, adapter: monitor.interface, span: 60, bits: monitor.bits, compact: true)
                .frame(height: 50)
            Divider()
            if let error = monitor.error {
                Text(error).foregroundStyle(Palette.danger).fixedSize(horizontal: false, vertical: true)
            } else {
                HStack {
                    Text("Top applications").font(.headline)
                    Spacer()
                    if monitor.report.flagged > 0 {
                        Label("\(monitor.report.flagged) flagged", systemImage: "flag.fill")
                            .font(.callout).foregroundStyle(Palette.danger)
                    }
                }
                if monitor.report.apps.isEmpty {
                    Text("Waiting for network activity…").foregroundStyle(.secondary)
                }
                ForEach(monitor.report.apps.prefix(5)) { app in
                    HStack(spacing: 7) {
                        AppIcon(app: app, size: 22)
                        Text(app.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(Speed(app.rate.total, bits: monitor.bits).text).monospacedDigit()
                    }.foregroundStyle(app.flagged ? Palette.danger : Palette.ink)
                }
            }
            Divider()
            HStack {
                Button("Open Monitor", action: openMonitor).buttonStyle(.borderedProminent)
                Spacer()
                Button("Quit MacNetViewer") { NSApp.terminate(nil) }.buttonStyle(.borderless)
            }
        }
        .padding(18).frame(width: 340)
    }

    private func rate(_ value: Double, down: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: down ? "arrow.down" : "arrow.up")
            Text(Speed(value, bits: monitor.bits).text).monospacedDigit()
        }.font(.system(size: 17, weight: .semibold)).foregroundStyle(down ? Palette.blue : Palette.teal)
            .frame(maxWidth: .infinity, alignment: .leading).lineLimit(1).minimumScaleFactor(0.75)
    }
}
