//
//  SettingsView.swift
//  xNotes
//

import SwiftUI
import MarkdownEditorKit
import AppKit
import ApplicationServices
import Combine
import UniformTypeIdentifiers

struct SettingsView: View {
    @StateObject private var loginItemManager = LoginItemManager()
    @EnvironmentObject var textExpansionStore: TextExpansionStore
    @EnvironmentObject var notesManager: NotesManager
    /// Result of the last export/backup action, shown below the buttons.
    @State private var exportOutcome: NotesExporter.Outcome?

    @AppStorage("showDockIcon") private var showDockIcon = false
    @AppStorage("keepWindowOpen") private var keepWindowOpen = false
    @AppStorage("editorFontName") private var editorFontName: String = "SF Mono"
    @AppStorage("editorFontSize") private var editorFontSize: Double = 14
    @AppStorage("editorTheme") private var editorThemeName: String = MarkdownEditorTheme.systemThemeName
    @AppStorage("editorShowsLineNumbers") private var editorShowsLineNumbers: Bool = false
    @AppStorage("clipboardMaxItems") private var clipboardMaxItems: Int = 200
    @AppStorage("clipboardLineLimit") private var clipboardLineLimit: Int = 4
    @AppStorage(ClipboardRowMetrics.fontSizeKey) private var clipboardFontSize: Double = ClipboardRowMetrics.defaultFontSize
    @AppStorage("clipboardShowsScrollBar") private var clipboardShowsScrollBar = true
    @AppStorage("pasteAsPlainText") private var pasteAsPlainText: Bool = false
    @AppStorage("pasteNormalizeLF") private var pasteNormalizeLF: Bool = true
    @AppStorage("pasteTrimTrailingWhitespace") private var pasteTrimTrailingWhitespace: Bool = true
    @AppStorage("hotkeyEnabled") private var hotkeyEnabled: Bool = false
    @AppStorage("hotkeyKeyCode") private var hotkeyKeyCode: Int = -1
    @AppStorage("hotkeyModifiers") private var hotkeyModifiers: Int = 0
    @AppStorage("hotkeyMode") private var hotkeyMode: String = PanelMode.full.rawValue
    @AppStorage(HotkeyManager.triggerKey) private var hotkeyTrigger: String = HotkeyManager.Trigger.keyCombination.rawValue
    @AppStorage(HotkeyManager.doubleTapModifierKey) private var hotkeyDoubleTapModifier: String = DoubleTapModifier.command.rawValue
    /// Checked every second while the double-tap shortcut is selected, so the hint
    /// disappears as soon as the permission is granted in System Settings.
    @State private var hasAccessibilityPermission = ModifierDoubleTapDetector.hasPermission
    @AppStorage("textExpansionEnabled") private var textExpansionEnabled: Bool = false
    @AppStorage("tabAutoDeleteDays") private var tabAutoDeleteDays: Int = 7
    @AppStorage("tabRainbowBorder") private var tabRainbowBorder: Bool = true
    @AppStorage(NotesManager.clipboardSaveImagesKey) private var clipboardSaveImages: Bool = true
    @AppStorage(NotesManager.clipboardSaveSensitiveKey) private var clipboardSaveSensitive: Bool = false
    @AppStorage(NotesManager.clipboardCleanLinksKey) private var clipboardCleanLinks: Bool = true
    @AppStorage(CloudSyncManager.enabledKey) private var syncEnabled = false
    @AppStorage(CloudSyncManager.folderPathKey) private var syncFolderPath = ""
    @ObservedObject private var cloudSync = CloudSyncManager.shared
    @AppStorage(AppDelegate.statusMenuClipboardCountKey) private var statusMenuClipboardCount: Int = AppDelegate.statusMenuClipboardCountDefault

    @ViewBuilder
    private var doubleTapSettings: some View {
        Picker("Key", selection: $hotkeyDoubleTapModifier) {
            ForEach(DoubleTapModifier.allCases) { modifier in
                Text(modifier.displayName).tag(modifier.rawValue)
            }
        }
        .pickerStyle(.menu)
        .disabled(!hotkeyEnabled)
        Text("Press the key twice quickly on its own. Shortcuts like ⌘C don't count. If Dictation or Siri is set to the same key in System Settings, both react.")
            .font(.caption)
            .foregroundStyle(.secondary)
        if hotkeyEnabled && !hasAccessibilityPermission {
            HStack(alignment: .firstTextBaseline) {
                Label("xNotes needs Accessibility access to notice the key presses.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                Spacer()
                Button("Grant Access…") {
                    let options: NSDictionary = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as NSString: true]
                    _ = AXIsProcessTrustedWithOptions(options)
                }
            }
        }
    }

    var body: some View {
        Form {
            Section("General") {
                Toggle("Show Dock icon", isOn: $showDockIcon)
                    .onChange(of: showDockIcon) { _, value in
                        DockIconManager.apply(showDockIcon: value)
                    }
                Toggle("Launch at login", isOn: Binding(
                    get: { loginItemManager.isEnabled },
                    set: { loginItemManager.setEnabled($0) }
                ))
                if let error = loginItemManager.lastError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section("Editor") {
                Picker("Font", selection: $editorFontName) {
                    Text("SF Mono").tag("SF Mono")
                    Text("Menlo").tag("Menlo")
                    Text("Courier New").tag("Courier New")
                    Text("Monaco").tag("Monaco")
                    Text("System Monospaced").tag("__systemMonospaced__")
                    Text("System").tag("__system__")
                }
                .pickerStyle(.menu)

                Stepper(value: $editorFontSize, in: 10...32, step: 1) {
                    LabeledContent("Size") {
                        Text("\(Int(editorFontSize)) pt")
                            .foregroundColor(.secondary)
                    }
                }

                Picker("Theme", selection: $editorThemeName) {
                    ForEach(MarkdownEditorTheme.availableThemeNames, id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
                .pickerStyle(.menu)

                Toggle("Show line numbers", isOn: $editorShowsLineNumbers)
            }

            Section("Tabs") {
                Toggle("Rainbow border around tabs", isOn: $tabRainbowBorder)
                Text("Locked tabs get a rainbow border, unlocked ones a gray one that turns as auto-delete approaches.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Stepper(value: $tabAutoDeleteDays, in: 1...365, step: 1) {
                    HStack {
                        Text("Auto-delete Unlocked Tabs")
                        Spacer()
                        Text("\(tabAutoDeleteDays) days")
                            .foregroundColor(.secondary)
                    }
                }
                Text("Unlocked tabs are deleted after this duration since the last edit.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Stepper(value: $clipboardMaxItems, in: 50...1000, step: 10) {
                    HStack {
                        Text("Max Entries")
                        Spacer()
                        Text("\(clipboardMaxItems)")
                            .foregroundColor(.secondary)
                    }
                }

                Stepper(value: $clipboardFontSize, in: ClipboardRowMetrics.fontSizeRange, step: 1) {
                    HStack {
                        Text("Font Size")
                        Spacer()
                        Text("\(Int(clipboardFontSize)) pt")
                            .foregroundColor(.secondary)
                    }
                }

                Toggle("Show Scroll Bar", isOn: $clipboardShowsScrollBar)

                Stepper(value: $clipboardLineLimit, in: 1...12, step: 1) {
                    HStack {
                        Text("Max Lines per Item")
                        Spacer()
                        Text("\(clipboardLineLimit)")
                            .foregroundColor(.secondary)
                    }
                }

                Stepper(value: $statusMenuClipboardCount, in: 0...30, step: 1) {
                    HStack {
                        Text("Entries in Menu Bar Menu")
                        Spacer()
                        (statusMenuClipboardCount == 0 ? Text("Off") : Text(verbatim: "\(statusMenuClipboardCount)"))
                            .foregroundColor(.secondary)
                    }
                }
                .help("Latest clipboard entries shown when you right-click the menu bar icon")

                Toggle("Save Images", isOn: $clipboardSaveImages)
                Text("Screenshots and copied images are kept as PNG files (up to 30 MB each). They are not included in backups.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("Remove Tracking from Links", isOn: $clipboardCleanLinks)
                Text("Copied links are saved without tracking parameters such as utm_source or fbclid. Parameters a page needs (video, search term, page) are kept.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("Save Sensitive Entries", isOn: $clipboardSaveSensitive)
                Text("Password managers mark copied passwords as sensitive; copies from Apple's Passwords app and Keychain Access count as sensitive too. When off, xNotes doesn't record them. Entries marked as temporary or auto-generated are never recorded.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("Paste as Plain Text", isOn: $pasteAsPlainText)
                Text("When off, entries copied with formatting (RTF, HTML) are pasted with it. Edited or transformed entries are always pasted as plain text.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Normalize Line Endings to LF", isOn: $pasteNormalizeLF)
                    .disabled(!pasteAsPlainText)
                Toggle("Trim Trailing Whitespace", isOn: $pasteTrimTrailingWhitespace)
                    .disabled(!pasteAsPlainText)
            } header: {
                Text("Clipboard")
            } footer: {
                Text("Normalization applies to paste actions triggered from xNotes.")
            }

            Section("Global Hotkey") {
                Toggle("Enable global hotkey", isOn: $hotkeyEnabled)
                Picker("Shortcut", selection: $hotkeyTrigger) {
                    Text("Key Combination").tag(HotkeyManager.Trigger.keyCombination.rawValue)
                    Text("Press a Modifier Twice").tag(HotkeyManager.Trigger.doubleTap.rawValue)
                }
                .pickerStyle(.menu)
                .disabled(!hotkeyEnabled)
                if hotkeyTrigger == HotkeyManager.Trigger.doubleTap.rawValue {
                    doubleTapSettings
                } else {
                    HotkeyRecorderView(keyCode: $hotkeyKeyCode, modifiers: $hotkeyModifiers)
                        .disabled(!hotkeyEnabled)
                }
                Picker("Action", selection: $hotkeyMode) {
                    Text("Open Panel").tag(PanelMode.full.rawValue)
                    Text("Open Clipboard").tag(PanelMode.clipboard.rawValue)
                }
                .pickerStyle(.menu)
                .disabled(!hotkeyEnabled)
                Text("The panel opens near the current selection when possible, otherwise near the mouse pointer.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Text Expansions") {
                Toggle("Enable text expansions", isOn: $textExpansionEnabled)
                HStack {
                    Button("Export Rules") {
                        exportTextExpansions()
                    }
                    Button("Import Rules") {
                        importTextExpansions()
                    }
                }
                Text("Expansions are applied system-wide. Turn on Sync below to share them between your Macs.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            syncSection

            Section("Export & Backup") {
                LabeledContent("Notes as Text") {
                    HStack {
                        Button("Export to Desktop") {
                            NotesExporter.exportNotesToDesktop(from: notesManager) { exportOutcome = $0 }
                        }
                        .help("Saves ~/Desktop/xNotes-Export-YYYYMMDD.txt; a second export on the same day replaces it")
                        Button("Export As…") {
                            NotesExporter.exportNotesAs(from: notesManager) { exportOutcome = $0 }
                        }
                    }
                }
                LabeledContent("Backup (JSON)") {
                    HStack {
                        Button("Export Backup…") {
                            NotesExporter.exportBackup(from: notesManager) { exportOutcome = $0 }
                        }
                        Button("Import Backup…") {
                            NotesExporter.importBackup(into: notesManager) { exportOutcome = $0 }
                        }
                    }
                }
                switch exportOutcome {
                case .success(let message):
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .failure(let message):
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                case nil:
                    Text("A backup contains all tabs and the clipboard history (without images). Importing replaces the current tabs.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .padding(1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            guard hotkeyTrigger == HotkeyManager.Trigger.doubleTap.rawValue else { return }
            let trusted = ModifierDoubleTapDetector.hasPermission
            if trusted != hasAccessibilityPermission {
                hasAccessibilityPermission = trusted
            }
        }
        .onChange(of: textExpansionEnabled) { _, enabled in
            if enabled {
                AppDelegate.sharedTextExpansionEngine?.start()
            } else {
                AppDelegate.sharedTextExpansionEngine?.stop()
            }
        }
    }

    private var syncSection: some View {
        Section("Sync") {
            Toggle("Sync notes, text expansions and settings", isOn: $syncEnabled)
                .onChange(of: syncEnabled) { _, _ in
                    cloudSync.settingsDidChange()
                }
            LabeledContent("Folder") {
                HStack {
                    Text(syncFolderDisplayName)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(cloudSync.folderURL.path)
                    Button("Choose…") {
                        chooseSyncFolder()
                    }
                    if !syncFolderPath.isEmpty {
                        Button("Use iCloud Drive") {
                            syncFolderPath = ""
                            cloudSync.settingsDidChange()
                        }
                    }
                }
            }
            HStack {
                syncStatusText
                    .font(.caption)
                Spacer()
                Button("Sync Now") {
                    cloudSync.syncNow()
                }
                .disabled(!syncEnabled)
            }
            if syncFolderPath.isEmpty && !CloudSyncManager.isICloudDriveAvailable {
                Label("iCloud Drive is turned off. Turn it on in System Settings › Apple Account › iCloud, or choose another synced folder.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Text("Turn this on on every Mac. Each Mac keeps its own file in the folder. The clipboard history, hotkey, Dock icon and window position stay local. If a note was changed on two Macs at the same time, both versions are kept.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var syncFolderDisplayName: String {
        if syncFolderPath.isEmpty {
            return "iCloud Drive › xNotes"
        }
        return (syncFolderPath as NSString).abbreviatingWithTildeInPath
    }

    @ViewBuilder
    private var syncStatusText: some View {
        switch cloudSync.status {
        case .off:
            Text("Sync is off.")
                .foregroundStyle(.secondary)
        case .syncing:
            Text("Syncing…")
                .foregroundStyle(.secondary)
        case .synced(let date, let otherMacs):
            let macs = String(localized: "\(otherMacs) other Macs")
            Text("Last synced \(date.formatted(date: .omitted, time: .standard)) with \(macs).")
                .foregroundStyle(.secondary)
        case .failed(let message):
            Text(message)
                .foregroundStyle(.red)
        }
    }

    private func chooseSyncFolder() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose Sync Folder")
        panel.message = String(localized: "Choose a folder that is synced between your Macs. Use the same folder on every Mac.")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = CloudSyncManager.isICloudDriveAvailable ? CloudSyncManager.iCloudDriveURL : nil
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            syncFolderPath = url.path == CloudSyncManager.defaultFolderURL.path ? "" : url.path
            cloudSync.settingsDidChange()
        }
    }

    private func exportTextExpansions() {
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Text Expansions")
        panel.allowedContentTypes = [UTType.json]
        panel.nameFieldStringValue = NotesExporter.datedFileName("xNotes-TextExpansions", extension: "json")
        panel.canCreateDirectories = true
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            do {
                let data = try JSONEncoder().encode(textExpansionStore.rules)
                try data.write(to: url, options: .atomic)
            } catch {
                NSLog("Export text expansions failed: %@", error.localizedDescription)
            }
        }
    }

    private func importTextExpansions() {
        let panel = NSOpenPanel()
        panel.title = "Import Text Expansions"
        panel.allowedContentTypes = [UTType.json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            do {
                let data = try Data(contentsOf: url)
                let decoded = try JSONDecoder().decode([TextExpansionRule].self, from: data)
                textExpansionStore.rules = decoded
            } catch {
                NSLog("Import text expansions failed: %@", error.localizedDescription)
            }
        }
    }
}
