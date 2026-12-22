import SwiftUI

struct AnalyzerPanel: View {
    @ObservedObject var session: AnalyzerSession
    let snapshot: TrafficSnapshot
    @Environment(\.dismiss) private var dismiss
    @State private var flagsOnly: Bool
    @State private var review: TrafficSnapshot.Review?
    @State private var tab = Tab.findings
    @State private var answer = ""
    @State private var error: String?
    @State private var operation: Task<Void, Never>?

    private enum Tab: String, CaseIterable {
        case findings = "Local findings", preview = "Data to send", response = "ChatGPT review"
    }

    init(session: AnalyzerSession, snapshot: TrafficSnapshot) {
        self.session = session
        self.snapshot = snapshot
        _flagsOnly = State(initialValue: snapshot.flaggedOnly)
    }

    private var busy: Bool { session.busy != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Traffic analyzer").font(.title2.bold())
                    Text("\(snapshot.interface)  ·  Snapshot at \(snapshot.date.formatted(date: .omitted, time: .standard))")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Flagged sockets only", isOn: $flagsOnly)
                    .disabled(busy || snapshot.flaggedOnly)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            feeds
            Picker("Review", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let review {
                        switch tab {
                        case .findings: findings(review)
                        case .preview:
                            Text(verbatim: review.preview).font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                        case .response:
                            if answer.isEmpty {
                                Text("Use Send to ChatGPT to review this snapshot.").foregroundStyle(.secondary)
                            } else {
                                Text("Verify AI suggestions against the local findings and vendor advisories.")
                                    .font(.callout).foregroundStyle(.secondary)
                                Text(verbatim: answer).textSelection(.enabled)
                                Divider()
                                ForEach(review.apps) { app in Text("App \(app.id)  ·  \(app.localName)") }
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            .background(.background, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            if let status = session.busy {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(status)
                    Spacer()
                    if operation != nil { Button("Cancel") { operation?.cancel() } }
                }
            }
            Divider()
            accountControls.disabled(busy)
            Text("Send shares the preview with OpenAI and uses your ChatGPT plan. It includes ports, rates, flag reasons and matching product details. IP addresses, paths and PIDs stay here.")
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        .padding(20).frame(width: 710, height: 590)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { rebuild() }
        .onChange(of: flagsOnly) { rebuild() }
        .onChange(of: session.catalogs?.checked) { rebuild() }
        .onDisappear { operation?.cancel() }
    }

    private var feeds: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                if let catalogs = session.catalogs {
                    Text("NVD recent  ·  \(catalogs.nvd?.published ?? "Unavailable")     CISA KEV  ·  \(catalogs.kev?.published ?? "Unavailable")")
                        .font(.headline)
                    if catalogs.nvd == nil || catalogs.kev == nil {
                        Text("Some sources failed. Check your connection and retry.").foregroundStyle(.orange)
                    } else {
                        Text("Checked at \(catalogs.checked.formatted(date: .omitted, time: .shortened)). Recent CVEs may lack product data.")
                    }
                } else {
                    Text("Check for recent CVEs").font(.headline)
                    Text("Download public NIST and CISA feeds. Traffic stays on this Mac.")
                }
            }.font(.callout)
            Spacer()
            Button("Update CVEs") {
                run("Downloading public CVE feeds…") {
                    let catalogs = await Catalogs.refresh()
                    try Task.checkCancellation()
                    session.catalogs = catalogs
                }
            }.disabled(busy)
        }
    }

    @ViewBuilder private func findings(_ review: TrafficSnapshot.Review) -> some View {
        if review.apps.isEmpty {
            Text("No flagged sockets in this snapshot.").foregroundStyle(.secondary)
        } else {
            Text("Apps shown  \(review.apps.count) / \(review.totalApps)  ·  Up to 5 socket rows per app, flags first")
                .font(.headline)
            Text("Matches use local app names and available versions. A match can include patched software. Socket data alone can’t confirm exploitation or rule it out.")
                .foregroundStyle(.secondary).font(.callout)
            ForEach(review.apps) { app in
                Divider()
                HStack {
                    Text("\(app.id)  \(app.localName)").font(.headline).lineLimit(1)
                    if let version = app.version { Text(version).foregroundStyle(.secondary) }
                    Spacer()
                    Text("\(app.sockets) \(app.sockets == 1 ? "socket" : "sockets")").foregroundStyle(.secondary)
                    if app.flaggedSockets > 0 {
                        Label("\(app.flaggedSockets) flagged", systemImage: "flag.fill").foregroundStyle(Palette.danger)
                    }
                }
                ForEach(Array(app.samples.enumerated()), id: \.offset) { _, sample in
                    let local = sample.localPort.map(String.init) ?? "*"
                    let remote = sample.remotePort.map(String.init) ?? "*"
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(sample.transport)  ·  Local \(local)  ·  Remote \(remote)  ·  \(sample.peer)  ·  ↓ \(Speed(sample.downBytesPerSecond, bits: false).text)   ↑ \(Speed(sample.upBytesPerSecond, bits: false).text)")
                            .foregroundStyle(.secondary)
                        if !sample.flags.isEmpty { Text(sample.flags.joined(separator: " ")).foregroundStyle(Palette.danger) }
                    }.font(.callout)
                }
                if app.advisories.isEmpty && session.catalogs?.available == true {
                    Text("No matching product advisory in the loaded feeds.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(Array(app.advisories.enumerated()), id: \.offset) { _, advisory in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Link(advisory.id, destination: advisory.url)
                            Text("\(advisory.source)  ·  \(advisory.date)  ·  \(advisory.product)").foregroundStyle(.secondary)
                        }
                        Text(advisory.versions?.includes(app.version) == true
                             ? "Name and version range match. Check vendor and platform." : "Name match only. Verify the affected versions.")
                            .fontWeight(.medium)
                        Text(verbatim: advisory.summary).textSelection(.enabled)
                    }.font(.callout)
                }
            }
        }
    }

    private var accountControls: some View {
        HStack {
            if let account = session.account {
                Text(account.email ?? account.registration.label).lineLimit(1).truncationMode(.middle)
                    .help("Plan usage enabled · \(account.registration.label)")
                Button("Sign out") {
                    answer = ""
                    run("Signing out…") {
                        do { try await session.disconnect() }
                        catch { self.error = "Signed out locally. Remote revocation was not confirmed. Check ChatGPT settings." }
                    }
                }
            } else if session.registrations.isEmpty {
                Button("Continue with ChatGPT") { signIn(nil) }.buttonStyle(.borderedProminent)
            } else {
                Menu("Continue with ChatGPT") {
                    ForEach(session.registrations) { saved in Button(saved.label) { signIn(saved) } }
                    Divider()
                    Button("Add account or workspace") { signIn(nil) }
                }.fixedSize()
            }
            Link("Manage usage", destination: URL(string: "https://chatgpt.com/settings/usage")!)
            Spacer()
            if session.account != nil {
                if session.models.isEmpty {
                    Button("Retry models") { run("Loading models…") { try await session.loadModels() } }
                } else {
                    Picker("Model", selection: $session.model) {
                        ForEach(session.models) { Text($0.display_name).tag($0.slug) }
                    }.labelsHidden().frame(width: 145)
                }
            }
            Button("Send to ChatGPT") { send() }
                .buttonStyle(.borderedProminent)
                .disabled(session.model.isEmpty || review?.apps.isEmpty != false || session.catalogs?.available != true)
                .help("Requires a connected account, traffic and at least one CVE feed.")
        }
    }

    private func rebuild() {
        answer = ""
        tab = .findings
        review = snapshot.review(catalogs: session.catalogs ?? Catalogs(), onlyFlags: flagsOnly)
    }

    private func signIn(_ registration: ChatGPTAccount.Registration?) {
        run("Complete sign-in in your browser…") { try await session.connect(registration) }
    }

    private func send() {
        guard let review, !review.preview.isEmpty, let catalogs = session.catalogs, catalogs.available else { return }
        guard Date().timeIntervalSince(catalogs.checked) < 7200 else {
            error = "Update CVEs before sending. The last check was over two hours ago."
            return
        }
        answer = ""
        run("Reviewing this snapshot with ChatGPT…") {
            let account = try await session.authorized()
            let result = try await ChatGPTReview.analyze(review, model: session.model, access: account.access)
            try Task.checkCancellation()
            answer = result
            tab = .response
        }
    }

    private func run(_ status: String, action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        session.busy = status
        error = nil
        operation = Task { @MainActor in
            defer { session.busy = nil; operation = nil }
            do { try await action() }
            catch {
                if !Task.isCancelled {
                    self.error = (error as? AnalyzerError ?? .service).localizedDescription
                }
            }
        }
    }
}
