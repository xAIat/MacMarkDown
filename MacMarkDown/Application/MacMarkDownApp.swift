import SwiftUI
import MacMarkDownKit

@main
struct MacMarkDownApp: App {

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var preferences = Preferences.shared
    @State private var recentDocuments = RecentDocumentsStore.shared
    @State private var plugIns = PlugInManager.shared
    @State private var session = DocumentSession.shared

    var body: some Scene {
        WindowGroup("MacMarkDown", id: Constants.mainWindowID) {
            ContentView()
                .environment(preferences)
        }
        // Documents are not persisted by window identity, so letting AppKit
        // restore every window from the previous session would reopen several
        // blank untitled copies. Launch with one blank window; users can still
        // open additional windows explicitly with New Window (⌘N).
        .restorationBehavior(.disabled)
        .commands {
            if UpdateConfiguration.isConfigured() {
                CommandGroup(after: .appInfo) {
                    Button("Check for Updates…") {
                        if let delegate = NSApp.delegate as? AppDelegate, delegate.isUpdaterAvailable {
                            delegate.checkForUpdates(nil)
                        } else {
                            Self.showUpdatesAlert()
                        }
                    }
                }
            }
            // Keep SwiftUI's standard File items (New Window, Open, Close,
            // Close All) and append our document commands after them.
            CommandGroup(after: .newItem) {
                Button("Open…") {
                    post(.openDocumentRequest)
                }
                .keyboardShortcut("o", modifiers: .command)
                Menu("Open Recent") {
                    ForEach(recentDocuments.urls, id: \.self) { url in
                        Button(url.lastPathComponent) {
                            NotificationCenter.default.post(
                                name: .openRecentDocumentRequest,
                                object: nil,
                                userInfo: [Constants.recentDocumentURLUserInfoKey: url]
                            )
                        }
                    }
                    if !recentDocuments.urls.isEmpty {
                        Divider()
                        Button("Clear Menu") {
                            recentDocuments.clear()
                        }
                    }
                }
                .disabled(recentDocuments.urls.isEmpty)
            }
            CommandGroup(after: .saveItem) {
                Button("Save") {
                    post(.saveDocumentRequest)
                }
                .keyboardShortcut("s", modifiers: .command)
                Button("Save As…") {
                    post(.saveDocumentAsRequest)
                }
                .keyboardShortcut("S", modifiers: [.command, .shift])
                Divider()
                Button("Revert to Saved") {
                    post(.revertDocumentRequest)
                }
                .disabled(!session.isCurrentDocumentBound)
                Divider()
                Button("Export HTML…") {
                    post(.exportHTMLRequest)
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                Button("Export PDF…") {
                    post(.exportPDFRequest)
                }
                .keyboardShortcut("e", modifiers: [.command, .option])
                Menu("Batch Export") {
                    Button("Batch Export HTML…") {
                        post(.batchExportHTMLRequest)
                    }
                    Button("Batch Export PDF…") {
                        post(.batchExportPDFRequest)
                    }
                }
                Divider()
                Button("Page Setup…") {
                    Self.showPageSetup()
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                Button("Print…") {
                    post(.printDocumentRequest)
                }
                .keyboardShortcut("p", modifiers: .command)
                Button("Copy HTML") {
                    post(.copyHTMLRequest)
                }
                .keyboardShortcut("c", modifiers: [.command, .option])
            }
            CommandGroup(after: .toolbar) {
                Button("Show/Hide Toolbar") {
                    NotificationCenter.default.post(name: .toggleToolbar, object: nil)
                }
                .keyboardShortcut("t", modifiers: [.command, .option])
                Button("Toggle Editor Pane") {
                    NotificationCenter.default.post(name: .toggleEditorPane, object: nil)
                }
                .keyboardShortcut("1", modifiers: [.command, .control])
                Button("Toggle Preview Pane") {
                    NotificationCenter.default.post(name: .togglePreviewPane, object: nil)
                }
                .keyboardShortcut("2", modifiers: [.command, .control])
                Button("Toggle Outline") {
                    NotificationCenter.default.post(name: .toggleOutline, object: nil)
                }
                .keyboardShortcut("o", modifiers: [.command, .option])
                Divider()
                Button("Left 1:1 Right") {
                    NotificationCenter.default.post(name: .setEqualSplit, object: nil)
                }
                Button("Left 1:3 Right") {
                    NotificationCenter.default.post(name: .setEditorQuarter, object: nil)
                }
                Button("Left 3:1 Right") {
                    NotificationCenter.default.post(name: .setEditorThreeQuarters, object: nil)
                }
                Divider()
                Button("Render Markdown") {
                    NotificationCenter.default.post(name: .renderDocumentRequest, object: nil)
                }
                .keyboardShortcut("r", modifiers: .command)
            }
            CommandMenu("Format") {
                Button("Strong") { postFormat(.strong) }
                    .keyboardShortcut("b", modifiers: .command)
                Button("Emphasize") { postFormat(.emphasis) }
                    .keyboardShortcut("i", modifiers: .command)
                Button("Inline Code") { postFormat(.inlineCode) }
                    .keyboardShortcut("k", modifiers: .command)
                Button("Strikethrough") { postFormat(.strikethrough) }
                    .keyboardShortcut("s", modifiers: [.command, .control])
                Button("Underline") { postFormat(.underline) }
                    .keyboardShortcut("u", modifiers: .command)
                Button("Highlight") { postFormat(.highlight) }
                    .keyboardShortcut("h", modifiers: [.command, .shift])
                Button("Comment") { postFormat(.comment) }
                    .keyboardShortcut("/", modifiers: [.command, .option])
                Divider()
                Button("Link") { postFormat(.link) }
                Button("Image") { postFormat(.image) }
                Divider()
                Button("Paragraph") { postFormat(.paragraph) }
                    .keyboardShortcut("0", modifiers: .command)
                Button("Heading 1") { postFormat(.h1) }
                    .keyboardShortcut("1", modifiers: .command)
                Button("Heading 2") { postFormat(.h2) }
                    .keyboardShortcut("2", modifiers: .command)
                Button("Heading 3") { postFormat(.h3) }
                    .keyboardShortcut("3", modifiers: .command)
                Button("Heading 4") { postFormat(.h4) }
                    .keyboardShortcut("4", modifiers: .command)
                Button("Heading 5") { postFormat(.h5) }
                    .keyboardShortcut("5", modifiers: .command)
                Button("Heading 6") { postFormat(.h6) }
                    .keyboardShortcut("6", modifiers: .command)
                Divider()
                Button("Unordered List") { postFormat(.unorderedList) }
                    .keyboardShortcut("u", modifiers: [.command, .control])
                Button("Ordered List") { postFormat(.orderedList) }
                    .keyboardShortcut("o", modifiers: [.command, .control])
                Button("Task List") { postFormat(.taskList) }
                Divider()
                Button("Horizontal Rule") { postFormat(.horizontalRule) }
                Button("Blockquote") { postFormat(.blockquote) }
                    .keyboardShortcut("b", modifiers: [.command, .control])
                Divider()
                Button("Indent") { postFormat(.indent) }
                    .keyboardShortcut("]", modifiers: .command)
                Button("Unindent") { postFormat(.unindent) }
                    .keyboardShortcut("[", modifiers: .command)
                Divider()
                Button("New Paragraph") { postFormat(.newParagraph) }
                    .keyboardShortcut(.return, modifiers: .command)
            }
            CommandGroup(replacing: .help) {
                Button("MacMarkDown Help") {
                    Self.openBundledDocument("help")
                }
                Button("Contributing to MacMarkDown") {
                    Self.openBundledDocument("contribute")
                }
            }
            CommandMenu("Plug-ins") {
                if plugIns.entries.isEmpty {
                    Button("No Plug-ins Installed") {}
                        .disabled(true)
                } else {
                    ForEach(plugIns.entries) { entry in
                        Button(entry.descriptor.name.isEmpty ? String(localized: "Untitled Plug-in") : entry.descriptor.name) {
                            entry.plugIn.run(nil)
                        }
                    }
                }
                Divider()
                SettingsLink {
                    Text("Plug-in Settings…")
                }
                Button("Reload Plug-ins") {
                    plugIns.reload()
                }
            }
        }

        Settings {
            SettingsView()
                .environment(preferences)
        }
    }

    private func post(_ name: Notification.Name) {
        NotificationCenter.default.post(name: name, object: nil)
    }

    private func postFormat(_ command: EditorFormatCommand) {
        NotificationCenter.default.post(
            name: .formatCommandRequest,
            object: nil,
            userInfo: [Constants.formatCommandUserInfoKey: command.rawValue]
        )
    }

    /// Opens a bundled Markdown document (help/contribute) in the user's
    /// default Markdown application.
    private static func openBundledDocument(_ name: String) {
        AppDelegate.openBundledDocument(name)
    }

    /// Shows the system page-setup dialog, editing the shared print info used
    /// by Print/Export PDF.
    private static func showPageSetup() {
        NSPageLayout().runModal(with: NSPrintInfo.shared)
    }

    /// Fallback alert shown when a feed is configured but Sparkle's updater
    /// controller could not be started.
    private static func showUpdatesAlert() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Updates Are Not Configured")
        alert.informativeText = String(localized: "Automatic updates are not configured. Set SUFeedURL and SUPublicEDKey to enable Sparkle updates.")
        alert.addButton(withTitle: String(localized: "OK"))
        alert.runModal()
    }
}

struct ContentView: View {
    var body: some View {
        DocumentView()
    }
}