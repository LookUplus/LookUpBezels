import AppKit
import SwiftUI
@preconcurrency import UserNotifications

@main
struct LookUpBezelsApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = BezelAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class BezelAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private let monitor = MonitorRuntime()
    private let selection = DashboardSelection()
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        BezelAppearanceMode.load().apply()
        UNUserNotificationCenter.current().delegate = self
        monitor.start()
        if !ProcessInfo.processInfo.arguments.contains("--background") { showWindow() }
    }

    func applicationDidBecomeActive(_ notification: Notification) { monitor.refreshSystemStatus() }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return false
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                           withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let identifier = response.notification.request.identifier
        await MainActor.run {
            if let job = monitor.state.jobs.first(where: { job in
                guard let license = job.license else { return false }
                return monitor.needsReview(job) && identifier == "terms-\(license.id)"
            }) {
                selection.license = job.license
            }
            selection.activityFilter = nil
            selection.page = .activity
            showWindow()
        }
    }

    private func showWindow() {
        let mainWindow = window ?? makeWindow()
        window = mainWindow
        if mainWindow.isMiniaturized { mainWindow.deminiaturize(nil) }
        NSApplication.shared.activate()
        mainWindow.makeKeyAndOrderFront(nil)
        monitor.refreshSystemStatus()
    }

    private func makeWindow() -> NSWindow {
        let window = BezelWindow(contentRect: CGRect(x: 0, y: 0, width: 1_035, height: 680),
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                 backing: .buffered, defer: false)
        window.findInCatalog = { [weak self] in self?.selection.findInCatalog() }
        window.title = "LookUp Bezels"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.contentMinSize = NSSize(width: 900, height: 590)
        window.backgroundColor = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(srgbRed: 0x1F / 255.0, green: 0x22 / 255.0, blue: 0x30 / 255.0, alpha: 1)
                : NSColor(srgbRed: 0xF2 / 255.0, green: 0xF1 / 255.0, blue: 0xF6 / 255.0, alpha: 1)
        }
        window.contentView = NSHostingView(rootView: BezelDashboard(monitor: monitor, selection: selection))
        window.center()
        window.setFrameAutosaveName("LookUpBezelsMainWindow")
        return window
    }
}

private final class BezelWindow: NSWindow {
    var findInCatalog: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers == .command, event.charactersIgnoringModifiers == "f", attachedSheet == nil {
            findInCatalog?()
            return true
        }
        if modifiers == .command, event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
