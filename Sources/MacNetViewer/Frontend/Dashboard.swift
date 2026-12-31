import SwiftUI
import TrafficCore

enum TrafficFilter: String, CaseIterable {
    case all = "All", active = "Active", flagged = "Flagged"
}

struct Dashboard: View {
    @ObservedObject var monitor: Monitor
    @State private var filter = TrafficFilter.all
    @State private var search = ""
    @State private var settings = false
    @State private var snapshot: TrafficSnapshot?
    @State private var expanded = Set<String>()
    @State private var process: ProcessIdentity?
    @State private var appQuit: AppQuit?
    @State private var stopError: String?
    @FocusState private var searching: Bool

    private var shown: [AppTraffic] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return monitor.report.apps.filter { app in
            if filter == .active && app.rate.total == 0 { return false }
            if filter == .flagged && !app.flagged { return false }
            return query.isEmpty || app.name.localizedCaseInsensitiveContains(query) ||
                app.connections.contains { $0.searchText.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        let apps = shown
        VStack(spacing: 0) {
            ActivityPanel(monitor: monitor).frame(height: 182)
            if let alert = monitor.selectedAlert {
                HStack(spacing: 10) {
                    Image(systemName: "flag.fill").foregroundStyle(Palette.danger)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(alert.title).font(.headline)
                        Text(alert.body).font(.callout).foregroundStyle(Palette.muted)
                    }
                    Spacer()
                    Text(alert.date, format: .dateTime.month().day().hour().minute().second())
                        .font(.callout).foregroundStyle(Palette.muted)
                    Button { monitor.selectedAlert = nil } label: {
                        Label("Dismiss alert", systemImage: "xmark.circle.fill")
                    }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Palette.muted)
                }
                .padding(12)
                .background(Palette.danger.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                .padding(.top, 12)
            }
            controls
            VStack(spacing: 0) {
                ColumnLabels().padding(.trailing, NSScroller.preferredScrollerStyle == .legacy
                    ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0)
                    .background(Palette.head)
                if apps.isEmpty {
                    empty.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(apps) { app in
                                ApplicationRow(app: app, bits: monitor.bits,
                                    peak: apps.first?.rate.total ?? 0, expanded: expanded.contains(app.id),
                                    search: search, toggle: {
                                        if !expanded.insert(app.id).inserted { expanded.remove(app.id) }
                                    }, stop: { process = $0 }, stopApp: {
                                        let plan = monitor.planQuit(app)
                                        if let reason = plan.refusal { stopError = reason } else { appQuit = plan }
                                    }).equatable()
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .panel(radius: 14)
            footer(apps)
        }
        .foregroundStyle(Palette.ink)
        .padding(.horizontal, 22).padding(.top, 10)
        .background(Palette.backdrop.ignoresSafeArea())
        .toolbarBackground(.hidden, for: .windowToolbar)
        .onChange(of: monitor.selectedAlert?.id, initial: true) { _, id in
            guard id != nil else { return }
            search = ""
            settings = false
            filter = .flagged
            expanded = Set(monitor.report.apps.filter(\.flagged).map(\.id))
        }
        .sheet(item: $snapshot) { snapshot in
            AnalyzerPanel(session: monitor.analyzer, snapshot: snapshot)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                HStack(spacing: 9) {
                    MacNetViewerIcon(size: 31)
                    Text("MacNetViewer").font(.system(size: 17, weight: .semibold))
                    StatusLabel(monitor: monitor).padding(.leading, 3)
                }
            }
            if #available(macOS 26.0, *) {
                ToolbarSpacer(.flexible, placement: .primaryAction)
            }
            ToolbarItem(placement: .primaryAction) {
                AdapterMenu(monitor: monitor).labelStyle(.titleAndIcon)
                    .frame(width: monitor.interface.isEmpty ? 143 : 215)
            }
            ToolbarItem(placement: .primaryAction) { PauseButton(monitor: monitor) }
            ToolbarItem(placement: .primaryAction) {
                Button { searching = false; settings.toggle() } label: { Label("Settings", systemImage: "gearshape") }
                    .help("Monitor settings").keyboardShortcut(",", modifiers: .command)
                    .popover(isPresented: $settings, arrowEdge: .bottom) { SettingsPanel(monitor: monitor) }
            }
        }
        .background {
            Button("Find") { searching = true }.keyboardShortcut("f").hidden()
        }
        .alert("Quit \(process?.name ?? "process")?", isPresented: Binding(
            get: { process != nil }, set: { if !$0 { process = nil } }), presenting: process) { target in
            Button("Quit") { stopError = monitor.stopProcess(target, force: false) }
            Button("Force Quit", role: .destructive) { stopError = monitor.stopProcess(target, force: true) }
            Button("Cancel", role: .cancel) {}
        } message: { target in
            Text("This affects the entire process (PID \(String(target.pid))) and all its connections. Force Quit ends it immediately and may lose unsaved work.\n\n\(target.path)")
        }
        .alert("Quit all of \(appQuit?.name ?? "app")?", isPresented: Binding(
            get: { appQuit != nil }, set: { if !$0 { appQuit = nil } }), presenting: appQuit) { target in
            Button("Quit App") { quit(target, force: false) }
            Button("Force Quit App", role: .destructive) { quit(target, force: true) }
            Button("Cancel", role: .cancel) {}
        } message: { target in
            Text("\(target.summary)\n\nAll their connections will close. Force Quit App ends them immediately and may lose unsaved work.\n\n\(target.location)")
        }
        .alert("Couldn’t quit completely", isPresented: Binding(get: { stopError != nil },
                                                              set: { if !$0 { stopError = nil } })) {
            Button("OK") {}
        } message: { Text(stopError ?? "") }
    }

    private func quit(_ target: AppQuit, force: Bool) {
        Task { stopError = await monitor.quitApp(target, force: force) }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Text("Applications").font(.system(size: 19, weight: .semibold))
            Text(String(monitor.report.apps.count)).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.muted).padding(.horizontal, 8).padding(.vertical, 3)
                .background(Palette.muted.opacity(0.10), in: Capsule())
            Spacer()
            Button {
                snapshot = TrafficSnapshot(date: monitor.updated ?? Date(), interface: monitor.catalog.title(monitor.interface),
                                           applications: shown, flaggedOnly: filter == .flagged)
            } label: {
                Label("Analyze", systemImage: "shield.lefthalf.filled")
            }
            .disabled(shown.isEmpty)
            .help("Review a snapshot of the displayed apps against recent CVEs and optionally ask ChatGPT")
            HStack(spacing: 3) {
                ForEach(TrafficFilter.allCases, id: \.self) { value in
                    let selected = filter == value
                    let warning = value == .flagged && monitor.report.flagged > 0
                    Button {
                        filter = value
                        if value != .flagged { monitor.selectedAlert = nil }
                    } label: {
                        HStack(spacing: 5) {
                            if value == .flagged { Image(systemName: "flag.fill").font(.system(size: 10)) }
                            Text(value.rawValue)
                            if value == .flagged { Text(String(monitor.report.flagged)).monospacedDigit() }
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(warning ? Palette.danger : selected ? Palette.ink : Palette.muted)
                        .padding(.horizontal, 12).frame(height: 26)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 7).fill(Palette.card)
                                    .shadow(color: .black.opacity(0.11), radius: 1.5, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                }
            }
            .padding(3).background(Palette.muted.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted)
                TextField("Search app, IP, or port", text: $search)
                    .textFieldStyle(.plain).focused($searching)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(Palette.muted)
                }
            }
            .padding(.horizontal, 11).frame(width: 224, height: 32)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(searching ? Palette.blue : Palette.line) }
        }.frame(height: 65)
    }

    @ViewBuilder private var empty: some View {
        if let error = monitor.error {
            ContentUnavailableView {
                Label("Monitoring unavailable", systemImage: "exclamationmark.triangle")
            } description: { Text(error) } actions: { Button("Retry") { monitor.start() } }
        } else if monitor.updated == nil && !monitor.paused {
            ProgressView("Reading network activity…").controlSize(.small)
        } else if !search.isEmpty {
            ContentUnavailableView.search(text: search)
        } else if filter == .flagged {
            ContentUnavailableView("No flagged traffic", systemImage: "checkmark.shield",
                description: Text("No current connections match your review rules."))
        } else {
            ContentUnavailableView("No \(filter == .active ? "active " : "")connections", systemImage: "network",
                description: Text(monitor.paused ? "Resume monitoring to refresh traffic." : "Waiting for traffic on the selected interface."))
        }
    }

    private func footer(_ apps: [AppTraffic]) -> some View {
        HStack(spacing: 9) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
            let count = apps.reduce(0) { $0 + $1.count }
            Text("\(count) \(count == 1 ? "socket" : "sockets")")
            Text("·")
            let active = apps.filter { $0.rate.total > 0 }.count
            Text("\(active) active \(active == 1 ? "app" : "apps")")
            if !expanded.isEmpty {
                Button("Collapse all") { expanded.removeAll() }.buttonStyle(.link)
            }
            Spacer()
            if let time = monitor.updated {
                Text(monitor.paused ? "Paused at" : "Updated")
                Text(time, format: .dateTime.hour().minute().second()).monospacedDigit()
                Text("·")
                Text("Every \(monitor.interval) s")
            }
        }.font(.system(size: 12)).foregroundStyle(Palette.muted).frame(height: 39)
    }
}
