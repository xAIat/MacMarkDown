import AppKit
import MacMarkDownKit
import Sparkle

/// Receives file-open events from the Finder (double-click, "Open With", or a
/// drop onto the Dock icon) and forwards them to the document view.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    /// Guards unsaved edits on quit. `DocumentView` installs the same kind of
    /// guard on the window for the close path.
    private let quitGuard = UnsavedChangesGuard()

    /// Sparkle's standard updater controller, created only when the build
    /// carries a real update feed and EdDSA public key.
    private var updaterController: SPUStandardUpdaterController?
    private var updateConfiguration: UpdateConfiguration?

    /// Whether the updater is active in this build.
    var isUpdaterAvailable: Bool { updaterController != nil }

    /// Runs before SwiftUI constructs the launch window so the first document
    /// view sees the suppress-on-launch preference in its `onAppear`.
    func applicationWillFinishLaunching(_ notification: Notification) {
        DocumentSession.shared.suppressNextBlankWindow =
            Preferences.shared.suppressUntitledDocumentOnLaunch
    }

    /// Reads the queue the `macmarkdown` CLI wrote before launching the app.
    func applicationDidFinishLaunching(_ notification: Notification) {
        configureUpdates()
        PlugInManager.shared.initializePlugIns()
        showFirstLaunchTipsIfNeeded()
        drainCLIHandoff(forLaunch: true)
    }

    /// Reopen (Dock click, `open -a`, or the CLI while the app is running).
    /// This is also what picks up piped stdin handed over through UserDefaults
    /// when no window exists yet.
    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        let drained = drainCLIHandoff(forLaunch: false)
        guard !flag else { return true }
        if !drained && !DocumentOpenQueue.shared.hasPending {
            // SwiftUI's WindowGroup also creates a window when this method
            // returns `true`. Open the replacement ourselves and return
            // `false` so reopening with no windows produces exactly one
            // Untitled window instead of two.
            let requested = DocumentSession.shared.requestNewWindow()
            return !requested
        }
        // The CLI handoff already requested windows when possible; if no
        // document view ever installed the opener hook, let SwiftUI create
        // the first window so it can drain the pending file.
        return !DocumentSession.shared.canOpenNewWindow
    }

    /// Consumes the CLI handoff suite. Returns `true` when paths were found.
    @discardableResult
    private func drainCLIHandoff(forLaunch: Bool) -> Bool {
        let defaults = UserDefaults(suiteName: Constants.cliHandoffSuiteName)
        var paths: [String] = []
        if let stored = defaults?.stringArray(forKey: Constants.filesToOpenOnNextLaunchKey) {
            paths.append(contentsOf: stored)
        }
        if let piped = defaults?.string(forKey: Constants.pipedContentFileKey) {
            paths.append(piped)
        }
        defaults?.removeObject(forKey: Constants.filesToOpenOnNextLaunchKey)
        defaults?.removeObject(forKey: Constants.pipedContentFileKey)
        guard !paths.isEmpty else { return false }
        let urls = paths.map { URL(fileURLWithPath: $0) }
        if forLaunch {
            // The launch window drains the first URL when it appears; extra
            // URLs are turned into new windows from `DocumentView.onAppear`.
            DocumentOpenQueue.shared.enqueueSilently(urls)
        } else {
            for url in urls {
                DocumentSession.shared.openFile(url)
            }
        }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let fileURLs = urls.compactMap(AppURLScheme.fileURL(from:))
        guard !fileURLs.isEmpty else { return }
        var reusedWindow = false
        for url in fileURLs {
            if DocumentSession.shared.openFile(url) { reusedWindow = true }
        }
        // `openFile` already requests a window when it queues a file, so only
        // fall back to opening one when nothing was reused and none is visible
        // (e.g. an app URL-scheme open with no file). Requesting unconditionally
        // produced a spurious extra blank window when launching by opening a
        // document.
        if !reusedWindow,
           !DocumentOpenQueue.shared.hasPending,
           !application.windows.contains(where: \.isVisible) {
            DocumentSession.shared.requestNewWindow()
        }
    }

    /// Keep the app alive when the window is closed so a later file-open
    /// request can bring it back, matching the usual macOS behavior.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Ask about unsaved edits in every open window before terminating.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        quitGuard.confirmCloseAll(DocumentSession.shared.documents)
            ? .terminateNow
            : .terminateCancel
    }

    /// Persist any pending autosave before the app exits (Cmd+Q).
    func applicationWillTerminate(_ notification: Notification) {
        DocumentSession.shared.flushAutosave()
    }

    // MARK: - Updates

    private func configureUpdates() {
        guard updaterController == nil,
              let configuration = UpdateConfiguration.current()
        else { return }
        updateConfiguration = configuration
        updaterController = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
    }

    /// Invoked by the Check for Updates… menu item.
    func checkForUpdates(_ sender: Any?) {
        if let updaterController {
            updaterController.checkForUpdates(sender)
        } else {
            let alert = NSAlert()
            alert.messageText = String(localized: "Updates Are Not Configured")
            alert.informativeText = String(localized: "Automatic updates are not configured. Set SUFeedURL and SUPublicEDKey to enable Sparkle updates.")
            alert.addButton(withTitle: String(localized: "OK"))
            alert.runModal()
        }
    }

    // MARK: - First launch

    /// On the very first launch, open the help and contributing documents so
    /// new users land on a readable starting point. The first-launch marker is
    /// only written once the bundled files were actually handed to the app, so
    /// a missing resource does not permanently suppress the tips.
    private func showFirstLaunchTipsIfNeeded() {
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: Constants.firstVersionInstalledKey) == nil else {
            return
        }
        let version = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        // Defer until the launch window exists so the documents open in front.
        DispatchQueue.main.async {
            let openedHelp = AppDelegate.openBundledDocument("help")
            let openedContribute = AppDelegate.openBundledDocument("contribute")
            if openedHelp || openedContribute {
                defaults.set(version, forKey: Constants.firstVersionInstalledKey)
            }
        }
    }

    /// Opens a bundled Markdown document (help/contribute) in MacMarkDown
    /// itself, routing it through the normal window/document queue.
    /// - Returns: `true` when the document was found and queued or opened.
    @discardableResult
    static func openBundledDocument(_ name: String) -> Bool {
        guard let url = Bundle.main.url(forResource: name, withExtension: "md") else {
            return false
        }
        DocumentSession.shared.openFile(url)
        return true
    }
}
