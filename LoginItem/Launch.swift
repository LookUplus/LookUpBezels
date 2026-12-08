import AppKit

@main
struct LaunchAtLogin {
    @MainActor
    static func main() {
        let identifier = "com.lookuplus.bezels"
        let parent = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        guard Bundle(url: parent)?.bundleIdentifier == identifier,
              NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty else { return }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.arguments = ["--background"]
        NSWorkspace.shared.openApplication(at: parent, configuration: configuration) { application, error in
            exit(application != nil && error == nil ? EXIT_SUCCESS : EXIT_FAILURE)
        }
        dispatchMain()
    }
}
