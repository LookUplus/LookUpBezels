import AppKit
import OSLog

@main
struct LaunchAtLogin {
    private static let identifier = "com.lookuplus.bezels"
    private static let log = Logger(subsystem: identifier, category: "LoginItem")

    @MainActor
    static func main() async {
        let parent = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        guard let bundle = Bundle(url: parent), bundle.bundleIdentifier == identifier,
              let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path) else {
            log.error("Login helper could not validate the containing app.")
            exit(EXIT_FAILURE)
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        configuration.arguments = ["--background"]

        // Launch Services may still be starting at login. Only retry failed open requests.
        for (index, delay) in [0, 2, 6].enumerated() {
            if delay > 0 {
                do { try await Task.sleep(for: .seconds(delay)) }
                catch { return }
            }
            let existing = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            if existing.contains(where: { !$0.isTerminated }) {
                log.notice("Main app already running at login.")
                return
            }

            do {
                let app = try await NSWorkspace.shared.openApplication(at: parent, configuration: configuration)
                guard app.bundleIdentifier == identifier, !app.isTerminated else {
                    log.error("The login launch completed without a running main app.")
                    exit(EXIT_FAILURE)
                }
                log.notice("Main app launched at login on attempt \(index + 1, privacy: .public).")
                return
            } catch is CancellationError {
                return
            } catch {
                let failure = error as NSError
                switch (failure.domain, failure.code) {
                case (NSCocoaErrorDomain, NSUserCancelledError), (NSOSStatusErrorDomain, Int(userCanceledErr)),
                     (NSPOSIXErrorDomain, Int(ECANCELED)):
                    log.notice("Login launch cancelled.")
                    return
                case (NSCocoaErrorDomain, NSFileReadNoPermissionError), (NSPOSIXErrorDomain, Int(EACCES)),
                     (NSPOSIXErrorDomain, Int(EPERM)):
                    log.error("Login launch denied with code \(failure.code, privacy: .public).")
                    exit(EXIT_FAILURE)
                default:
                    log.error("Login launch attempt \(index + 1, privacy: .public) failed with code \(failure.code, privacy: .public).")
                }
            }
        }
        exit(EXIT_FAILURE)
    }
}
