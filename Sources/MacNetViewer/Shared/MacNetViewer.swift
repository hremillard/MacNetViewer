import SwiftUI
import Combine
import TrafficCore

@main
struct MacNetViewer: App {
    @NSApplicationDelegateAdaptor(MenuController.self) private var controller
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        // A login launch has no initial Dashboard to supply this action.
        let _ = controller.openWindow = openWindow
        WindowGroup("MacNetViewer", id: "network") {
            Dashboard(monitor: controller.monitor)
                .frame(minWidth: 880, minHeight: 570)
                .onAppear { controller.dashboardAppeared() }
        }
        .deferMonitorPresentation()
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1080, height: 750)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Monitor") { controller.showMonitor() }
                    .keyboardShortcut("n")
            }
            CommandMenu("Monitor") {
                Button("Show Menu Bar Panel") { controller.togglePanel() }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                Button("Pause or Resume Monitoring") { controller.monitor.toggle() }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
            }
        }
    }
}

private extension Scene {
    func deferMonitorPresentation() -> some Scene {
        if #available(macOS 15, *) {
            // Wait for the launch event before showing anything, even after a
            // previous session ended with the monitor window still open.
            return self.defaultLaunchBehavior(.suppressed).restorationBehavior(.disabled)
        } else {
            return self
        }
    }
}

struct MacNetViewerIcon: View {
    let size: CGFloat

    // The packaged app carries the icon directly. SwiftPM uses its resource bundle.
    static let image: NSImage = {
        let bundle: Bundle = Bundle.main.bundleURL.pathExtension == "app" ? .main : .module
        guard let url = bundle.url(forResource: "AppIcon", withExtension: "icns"),
              let icon = NSImage(contentsOf: url) else { return NSApplication.shared.applicationIconImage }
        return icon
    }()

    var body: some View {
        Image(nsImage: Self.image)
            .resizable()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

@MainActor final class MenuController: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let monitor = Monitor()
    var openWindow: OpenWindowAction?
    private var menuBarOnly = false
    private var item: NSStatusItem?
    private let panel = NSPopover()
    private var observation: AnyCancellable?
    private var lastReadout: MenuBarReadout?

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.applicationIconImage = MacNetViewerIcon.image
        monitor.notifications.onOpen = { [weak self] alert in
            guard let self else { return }
            self.monitor.interface = ""
            self.monitor.selectedAlert = alert
            self.showMonitor()
        }
        monitor.notifications.configure()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        menuBarOnly = LaunchMode.current == .menuBar
        if menuBarOnly { NSApp.setActivationPolicy(.accessory) }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.item = item
        if let button = item.button {
            button.target = self
            button.action = #selector(pressed)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("MacNetViewer")
        }
        panel.behavior = .transient
        panel.delegate = self
        observation = monitor.objectWillChange.receive(on: RunLoop.main).sink { [weak self] in
            self?.updateItem()
        }
        updateItem()
        if !menuBarOnly {
            DispatchQueue.main.async { self.showMonitor() }
        }
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    func applicationDidBecomeActive(_ notification: Notification) {
        Task { await monitor.notifications.refreshPermission() }
    }

    func dashboardAppeared() {
        // macOS 14 lacks the SwiftUI scene launch and restoration modifiers.
        if #unavailable(macOS 15) {
            DispatchQueue.main.async {
                if self.menuBarOnly { self.monitorWindow?.close() }
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMonitor()
        return false
    }

    private func updateItem() {
        guard let item, let button = item.button else { return }
        let symbol = monitor.error != nil ? "exclamationmark.triangle" :
            monitor.paused ? "pause.circle" : "arrow.up.arrow.down"
        let rate = monitor.report.rate
        let readout = MenuBarReadout(symbol: symbol, status: monitor.status,
                                     download: Speed(rate.down, bits: monitor.bits).text,
                                     upload: Speed(rate.up, bits: monitor.bits).text,
                                     showSpeeds: monitor.showMenuBarSpeeds)
        guard readout != lastReadout else { return }
        let modeChanged = lastReadout?.showSpeeds != readout.showSpeeds
        if modeChanged {
            item.length = readout.showSpeeds ? NSStatusItem.variableLength : NSStatusItem.squareLength
        }
        if readout.showSpeeds || modeChanged || lastReadout?.symbol != symbol {
            button.image = readout.image()
        }
        button.toolTip = "MacNetViewer · " + readout.summary
        button.setAccessibilityValue(readout.summary)
        lastReadout = readout
    }

    @objc private func pressed() {
        if NSApp.currentEvent?.type == .rightMouseUp { showMonitor() }
        else { togglePanel() }
    }

    func togglePanel() {
        guard let button = item?.button else { return }
        if panel.isShown {
            panel.performClose(nil)
        } else {
            panel.contentViewController = NSHostingController(rootView:
                QuickView(monitor: monitor, openMonitor: { [weak self] in self?.showMonitor() }))
            panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    func popoverDidClose(_ notification: Notification) {
        panel.contentViewController = nil
    }

    private var monitorWindow: NSWindow? {
        NSApp.windows.first { $0.canBecomeMain && $0.title == "MacNetViewer" && ($0.isVisible || $0.isMiniaturized) }
    }

    func showMonitor() {
        if panel.isShown { panel.performClose(nil) }
        if menuBarOnly {
            menuBarOnly = false
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
        if let window = monitorWindow {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow?(id: "network")
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) { monitor.shutdown() }
}

enum Palette {
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
                           green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }
    static let backdrop = adaptive(0xF3F5F9, 0x191A1D)
    static let card = adaptive(0xFFFFFF, 0x242529)
    static let head = adaptive(0xF9FAFC, 0x2A2C31)
    static let line = adaptive(0xE1E5ED, 0x383B42)
    static let muted = adaptive(0x626D80, 0xA2ACBC)
    static let ink = adaptive(0x172138, 0xF1F3F9)
    static let blue = adaptive(0x1968EB, 0x63A4FF)
    static let teal = adaptive(0x008879, 0x43DDC1)
    static let green = adaptive(0x098454, 0x43D69A)
    static let danger = adaptive(0xCF303E, 0xFF6F78)
}

extension View {
    func panel(radius: CGFloat = 16) -> some View {
        self.background(Palette.card, in: RoundedRectangle(cornerRadius: radius))
            .clipShape(RoundedRectangle(cornerRadius: radius))
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(Palette.line, lineWidth: 0.8) }
            .shadow(color: .black.opacity(0.025), radius: 4, y: 2)
    }
}

struct StatusLabel: View {
    @ObservedObject var monitor: Monitor
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(monitor.statusColor).frame(width: 7, height: 7)
            Text(monitor.status).font(.system(size: 12, weight: .medium))
        }
        .foregroundStyle(monitor.statusColor).padding(.horizontal, 10).padding(.vertical, 4)
        .background(monitor.statusColor.opacity(0.10), in: Capsule())
    }
}

struct PauseButton: View {
    @ObservedObject var monitor: Monitor
    private var title: String {
        monitor.error != nil ? "Retry" : (monitor.paused ? "Resume monitoring" : "Pause monitoring")
    }
    var body: some View {
        Button { monitor.toggle() } label: {
            Label(title, systemImage: monitor.error != nil ? "arrow.clockwise" :
                    monitor.paused ? "play.fill" : "pause.fill")
        }.help(title)
    }
}

struct AppIcon: View {
    let app: AppTraffic
    var size: CGFloat = 34
    private static let cache = NSCache<NSString, NSImage>()

    private var icon: NSImage? {
        guard app.iconPath.hasSuffix(".app") else { return nil }
        if let icon = Self.cache.object(forKey: app.iconPath as NSString) { return icon }
        let image = NSWorkspace.shared.icon(forFile: app.iconPath)
        image.size = NSSize(width: 36, height: 36)
        Self.cache.countLimit = 160
        Self.cache.setObject(image, forKey: app.iconPath as NSString)
        return image
    }

    var body: some View {
        Group {
            if let image = icon {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                let system = app.iconPath.hasPrefix("/System/") || app.name.hasSuffix("d")
                Image(systemName: system ? "gearshape.2.fill" : "terminal.fill")
                    .font(.system(size: size * 0.45, weight: .medium))
                    .foregroundStyle(system ? Palette.muted : Palette.blue)
                    .frame(width: size * 0.84, height: size * 0.84)
                    .background((system ? Palette.muted : Palette.blue).opacity(0.12),
                                in: RoundedRectangle(cornerRadius: size * 0.22))
            }
        }.frame(width: size, height: size)
    }
}
