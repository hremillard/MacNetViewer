import ServiceManagement
import SwiftUI

enum LaunchMode {
    case monitor, menuBar

    // A Finder open event takes precedence over the user's login preference.
    // If there is no event, a registered background launch should stay quiet.
    init(event: NSAppleEventDescriptor?, loginEnabled: @autoclosure () -> Bool) {
        guard let event else {
            self = loginEnabled() ? .menuBar : .monitor
            return
        }
        let login = event.eventID == kAEOpenApplication &&
            event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        self = login ? .menuBar : .monitor
    }

    @MainActor static var current: Self {
        Self(event: NSAppleEventManager.shared().currentAppleEvent, loginEnabled: SMAppService.mainApp.status == .enabled)
    }
}

protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

struct LoginItemState {
    let status: SMAppService.Status
    let error: String?

    // A main app that has never been registered can report .notFound.
    // Both .notFound and .notRegistered must allow the first registration.
    var registered: Bool { status == .enabled || status == .requiresApproval }

    // Read back the system's answer, including when registration was denied.
    static func read(_ service: LoginItemService, setting enabled: Bool? = nil) -> Self {
        let initial = Self(status: service.status, error: nil)
        guard let enabled, initial.registered != enabled else { return initial }
        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
            let current = Self(status: service.status, error: nil)
            if current.registered != enabled {
                return Self(status: current.status, error: "Check MacNetViewer in System Settings → Login Items.")
            }
            return current
        } catch {
            let current = Self(status: service.status, error: nil)
            if current.registered == enabled { return current }
            return Self(status: current.status, error: error.localizedDescription)
        }
    }
}

struct LoginItemToggle: View {
    @State private var state: LoginItemState?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle("Start MacNetViewer at login", isOn: Binding(
                get: { state?.registered == true },
                set: { refresh(setting: $0) }
            ))
            .disabled(busy || state == nil)

            Group {
                if let error = state?.error {
                    Text("Couldn’t change login settings. \(error)").foregroundStyle(Palette.danger)
                } else if state?.status == .requiresApproval {
                    Text("Waiting for approval. Allow MacNetViewer in Login Items to start it at login.")
                } else {
                    Text("Starts in the menu bar with the main window closed.")
                }
            }
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if state?.status == .requiresApproval || state?.error != nil {
                Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                    .buttonStyle(.link)
            }
        }
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private func refresh(setting enabled: Bool? = nil) {
        guard !busy else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = LoginItemState.read(SMAppService.mainApp, setting: enabled)
            DispatchQueue.main.async {
                state = result
                busy = false
            }
        }
    }
}
