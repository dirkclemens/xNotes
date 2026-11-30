//
//  CloudSyncManager.swift
//  xNotes
//
//  Syncs note tabs and text expansions between Macs through a folder in iCloud Drive
//  (or any other synced folder). Uses plain files instead of CloudKit, so it needs no
//  iCloud entitlement and works with ad-hoc signed builds.
//
//  Folder layout: `<sync folder>/<device id>.json`, one file per Mac (see `SyncModels`).
//

import Foundation
import Combine
import CryptoKit
import IOKit

@MainActor
final class CloudSyncManager: ObservableObject {
    static let shared = CloudSyncManager()

    static let enabledKey = "iCloudSyncEnabled"
    /// Custom sync folder path; empty = `xNotes` in iCloud Drive.
    static let folderPathKey = "iCloudSyncFolderPath"

    enum Status: Equatable {
        case off
        case syncing
        case synced(Date, otherMacs: Int)
        case failed(String)
    }

    @Published private(set) var status: Status = .off

    /// Deletions are kept this long, files of Macs that haven't synced for this long are ignored.
    private let tombstoneLifetime: TimeInterval = 90 * 24 * 60 * 60
    private let staleDeviceAge: TimeInterval = 60 * 24 * 60 * 60

    private weak var notesManager: NotesManager?
    private var state: SyncDeviceFile
    private let stateURL = AppPaths.applicationSupport.appendingPathComponent("sync-state.json")
    private var lastWrittenData: Data?
    private var watcher: FolderWatcher?
    private var watchedFolder: URL?
    private var timer: Timer?
    private var pendingSync: Task<Void, Never>?
    private var isSyncing = false
    private var needsAnotherSync = false
    /// Set while remote changes are written into the app, so they aren't taken for local edits.
    private var isApplying = false
    private var hasRecordedSinceLaunch = false
    /// Settings are recorded only after this Mac first adopted the other Macs'
    /// settings (if there were any), so turning sync on doesn't overwrite them.
    private static let settingsJoinedKey = "iCloudSyncSettingsJoined"
    private var settingsJoined: Bool {
        get { UserDefaults.standard.bool(forKey: Self.settingsJoinedKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.settingsJoinedKey) }
    }
    private var defaultsObserver: NSObjectProtocol?
    private let ioQueue = DispatchQueue(label: "xNotes.CloudSync.io", qos: .utility)

    let deviceId: String = CloudSyncManager.makeDeviceId()
    let deviceName: String = Host.current().localizedName ?? "Mac"

    private init() {
        if let data = try? Data(contentsOf: stateURL),
           let decoded = try? JSONDecoder().decode(SyncDeviceFile.self, from: data) {
            state = decoded
        } else {
            state = SyncDeviceFile(deviceId: "", deviceName: "", updatedAt: .distantPast)
        }
        state.deviceId = deviceId
        state.deviceName = deviceName
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.localDataDidChange() }
        }
    }

    // MARK: - Settings

    var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: Self.enabledKey) && !DemoMode.isEnabled
    }

    static var iCloudDriveURL: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }

    static var isICloudDriveAvailable: Bool {
        FileManager.default.fileExists(atPath: iCloudDriveURL.path)
    }

    static var defaultFolderURL: URL {
        iCloudDriveURL.appendingPathComponent("xNotes", isDirectory: true)
    }

    var folderURL: URL {
        let path = UserDefaults.standard.string(forKey: Self.folderPathKey) ?? ""
        return path.isEmpty ? Self.defaultFolderURL : URL(fileURLWithPath: path, isDirectory: true)
    }

    /// Call after the toggle or the folder changed.
    func settingsDidChange() {
        restart()
    }

    // MARK: - Lifecycle

    func attach(notesManager: NotesManager) {
        self.notesManager = notesManager
        restart()
    }

    private func restart() {
        watcher = nil
        watchedFolder = nil
        timer?.invalidate()
        timer = nil
        pendingSync?.cancel()
        guard isEnabled, notesManager != nil else {
            status = .off
            return
        }
        // iCloud delivers changes as files appearing in the folder; the timer covers
        // anything the folder watcher misses (e.g. while iCloud Drive was offline).
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncNow() }
        }
        syncNow()
    }

    /// Something changed locally; syncs shortly after the editing pauses.
    func localDataDidChange() {
        guard !isApplying, isEnabled else { return }
        scheduleSync(after: 2)
    }

    func syncNow() {
        scheduleSync(after: 0)
    }

    private func scheduleSync(after delay: TimeInterval) {
        guard isEnabled, notesManager != nil else { return }
        pendingSync?.cancel()
        pendingSync = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            await self?.sync()
        }
    }

    /// Writes this Mac's state right away (e.g. before quitting).
    func flush() {
        guard isEnabled, notesManager != nil else { return }
        recordLocalState()
        persist(waitUntilWritten: true)
    }

    // MARK: - Sync

    private func sync() async {
        guard !isSyncing else {
            needsAnotherSync = true
            return
        }
        isSyncing = true
        defer {
            isSyncing = false
            if needsAnotherSync {
                needsAnotherSync = false
                scheduleSync(after: 0.5)
            }
        }

        let folder = folderURL
        if case .synced = status {} else { status = .syncing }

        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            status = .failed(String(localized: "Can't create the sync folder: \(error.localizedDescription)"))
            return
        }
        watch(folder)
        // Upload again if this Mac's file was removed from the folder.
        if !FileManager.default.fileExists(atPath: folder.appendingPathComponent(fileName(for: deviceId)).path) {
            lastWrittenData = nil
        }

        let ownFileName = fileName(for: deviceId)
        let staleAge = staleDeviceAge
        let remotes = await Task.detached(priority: .utility) {
            Self.readDeviceFiles(in: folder, excluding: ownFileName, maxAge: staleAge)
        }.value
        guard isEnabled, folderURL == folder else { return }

        // Edits made while the files were read count as local changes before merging.
        recordLocalState()
        if !settingsJoined {
            settingsJoined = true
            // Nothing to adopt: this Mac's settings are the first ones.
            if !remotes.contains(where: { !($0.settings?.liveItems.isEmpty ?? true) }) {
                recordLocalState()
            }
        }

        var notesChanged = false
        var expansionsChanged = false
        var settingsChanged = false
        var noteConflicts: [(note: SyncedNote, from: String)] = []
        for remote in remotes where remote.deviceId != deviceId {
            let notes = state.notes.merge(
                remote.notes,
                device: deviceId,
                isConflict: Self.isNoteConflict,
                duplicateKey: Self.noteDuplicateKey
            )
            notesChanged = notesChanged || notes.changed
            noteConflicts += notes.conflicts.map { (note: $0.localPayload, from: remote.deviceName) }
            let expansions = state.expansions.merge(remote.expansions, device: deviceId, duplicateKey: Self.expansionDuplicateKey)
            expansionsChanged = expansionsChanged || expansions.changed
            if let remoteSettings = remote.settings {
                var settings = state.settings ?? SyncCollection()
                let merged = settings.merge(remoteSettings, device: deviceId, isConflict: { _, _ in false })
                state.settings = settings
                settingsChanged = settingsChanged || merged.changed
            }
        }
        state.notes.pruneTombstones(olderThan: tombstoneLifetime)
        state.expansions.pruneTombstones(olderThan: tombstoneLifetime)
        state.settings?.pruneTombstones(olderThan: tombstoneLifetime)

        if notesChanged || expansionsChanged || settingsChanged || !noteConflicts.isEmpty {
            apply(
                notes: notesChanged || !noteConflicts.isEmpty,
                expansions: expansionsChanged,
                settings: settingsChanged,
                conflicts: noteConflicts
            )
        }
        persist(waitUntilWritten: false)
        status = .synced(Date(), otherMacs: remotes.count)
    }

    /// Writes the merged state into the app. Conflicting local versions of a note
    /// are kept as a separate note.
    private func apply(notes: Bool, expansions: Bool, settings: Bool, conflicts: [(note: SyncedNote, from: String)]) {
        isApplying = true
        defer { isApplying = false }
        if notes {
            notesManager?.applySyncedNotes(state.notes.liveItems)
            for (note, otherMac) in conflicts {
                notesManager?.addConflictCopy(of: note, thisMac: deviceName, otherMac: otherMac)
            }
        }
        if expansions {
            TextExpansionStore.shared.applySyncedRules(state.expansions.liveItems.map { id, payload in
                TextExpansionRule(
                    id: id,
                    trigger: payload.trigger,
                    replacement: payload.replacement,
                    isEnabled: payload.isEnabled
                )
            })
        }
        if settings, let synced = state.settings {
            SettingsSync.apply(synced.liveItems)
        }
        // Conflict copies are new local notes.
        recordLocalState()
    }

    private func recordLocalState() {
        guard let notesManager else { return }
        if !hasRecordedSinceLaunch {
            hasRecordedSinceLaunch = true
            discardStateIfLocalDataWasLost()
        }
        let notes = notesManager.tabs
            .filter { $0.kind == .note }
            .map { tab in
                (id: tab.id, payload: SyncedNote(
                    content: tab.content,
                    title: tab.title,
                    color: tab.color,
                    isLocked: tab.isLocked,
                    lastEditedAt: tab.lastEditedAt
                ))
            }
        let autoDeleteCutoff = autoDeleteCutoff(for: notesManager)
        state.notes.recordLocalState(
            notes,
            device: deviceId,
            lastChanged: { $0.lastEditedAt },
            isExpired: { !$0.isLocked && $0.lastEditedAt < autoDeleteCutoff }
        )
        let rules = TextExpansionStore.shared.rules.map { rule in
            (id: rule.id, payload: SyncedExpansion(
                trigger: rule.trigger,
                replacement: rule.replacement,
                isEnabled: rule.isEnabled
            ))
        }
        state.expansions.recordLocalState(rules, device: deviceId)
        if settingsJoined {
            var settings = state.settings ?? SyncCollection()
            settings.recordLocalState(SettingsSync.localItems(keeping: settings.liveItems), device: deviceId)
            state.settings = settings
        }
    }

    private func autoDeleteCutoff(for notesManager: NotesManager) -> Date {
        Date().addingTimeInterval(-TimeInterval(notesManager.autoDeleteDays() * 24 * 60 * 60))
    }

    /// If none of the synced items exists locally at launch, the local data was lost or
    /// replaced (e.g. a damaged tabs.json). Recording that as deletions would delete
    /// everything on the other Macs too, so start from scratch and fetch it back instead.
    private func discardStateIfLocalDataWasLost() {
        guard let notesManager else { return }
        // Notes removed by auto-delete at launch don't count as lost.
        let cutoff = autoDeleteCutoff(for: notesManager)
        let liveNotes = Set(state.notes.liveItems.filter { $0.payload.isLocked || $0.payload.lastEditedAt >= cutoff }.map(\.id))
        let localNotes = Set(notesManager.tabs.filter { $0.kind == .note }.map(\.id))
        if !liveNotes.isEmpty, liveNotes.isDisjoint(with: localNotes) {
            NSLog("[CloudSync] Local notes don't match the sync state; starting over.")
            state.notes = SyncCollection()
        }
        let liveRules = Set(state.expansions.liveItems.map(\.id))
        let localRules = Set(TextExpansionStore.shared.rules.map(\.id))
        if !liveRules.isEmpty, liveRules.isDisjoint(with: localRules) {
            NSLog("[CloudSync] Local expansions don't match the sync state; starting over.")
            state.expansions = SyncCollection()
        }
    }

    /// Saves the state locally and as this Mac's file in the sync folder (only if it changed).
    private func persist(waitUntilWritten: Bool) {
        state.updatedAt = Date()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // Compare without the timestamp, so an unchanged state isn't uploaded again.
        var comparable = state
        comparable.updatedAt = .distantPast
        guard let fingerprint = try? encoder.encode(comparable),
              fingerprint != lastWrittenData,
              let data = try? encoder.encode(state) else { return }
        lastWrittenData = fingerprint
        let stateURL = stateURL
        let remoteURL = folderURL.appendingPathComponent(fileName(for: deviceId))
        // Runs on the I/O queue, so it must not inherit the main actor's isolation.
        let work: @Sendable () -> Void = {
            Self.writeLocal(data, to: stateURL)
            Self.writeCoordinated(data, to: remoteURL)
        }
        if waitUntilWritten {
            ioQueue.sync(execute: work)
        } else {
            ioQueue.async(execute: work)
        }
    }

    private func watch(_ folder: URL) {
        guard watchedFolder != folder else { return }
        watchedFolder = folder
        // Our own writes trigger the watcher too; the resulting sync finds nothing new
        // and writes nothing, so this doesn't loop.
        watcher = FolderWatcher(url: folder, latency: 1.0) { [weak self] in
            Task { @MainActor in
                self?.scheduleSync(after: 0.5)
            }
        }
    }

    private func fileName(for device: String) -> String {
        "\(device).json"
    }

    // MARK: - Duplicates

    /// Only a different text is worth a conflict copy; title, color and lock simply
    /// follow the newer version.
    private static func isNoteConflict(_ local: SyncedNote, _ remote: SyncedNote?) -> Bool {
        guard !local.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return local.content != remote?.content
    }

    private static func noteDuplicateKey(_ note: SyncedNote) -> String? {
        // Empty notes are left alone: a new, still empty note mustn't vanish.
        guard !note.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (note.title ?? "") + "\u{0}" + note.content
    }

    private static func expansionDuplicateKey(_ rule: SyncedExpansion) -> String? {
        rule.trigger + "\u{0}" + rule.replacement
    }

    // MARK: - File access (off the main thread)

    nonisolated private static func readDeviceFiles(in folder: URL, excluding ownFileName: String, maxAge: TimeInterval) -> [SyncDeviceFile] {
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(atPath: folder.path) else { return [] }
        var result: [SyncDeviceFile] = []
        let cutoff = Date().addingTimeInterval(-maxAge)
        for name in names {
            // Files iCloud hasn't downloaded yet show up as ".<name>.icloud" on older systems.
            if name.hasPrefix("."), name.hasSuffix(".json.icloud") {
                try? fileManager.startDownloadingUbiquitousItem(at: folder.appendingPathComponent(name))
                continue
            }
            guard name.hasSuffix(".json"), name != ownFileName else { continue }
            let url = folder.appendingPathComponent(name)
            guard let data = readCoordinated(url),
                  let file = try? JSONDecoder().decode(SyncDeviceFile.self, from: data) else {
                NSLog("[CloudSync] Skipping unreadable file \(name)")
                continue
            }
            guard file.schemaVersion <= SyncDeviceFile.currentSchemaVersion else {
                NSLog("[CloudSync] Skipping \(name): written by a newer xNotes (schema \(file.schemaVersion))")
                continue
            }
            guard file.updatedAt >= cutoff else { continue }
            result.append(file)
        }
        return result
    }

    nonisolated private static func readCoordinated(_ url: URL) -> Data? {
        var data: Data?
        var coordinatorError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinatorError) { readURL in
            data = try? Data(contentsOf: readURL)
        }
        return data
    }

    nonisolated private static func writeCoordinated(_ data: Data, to url: URL) {
        var coordinatorError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinatorError) { writeURL in
            do {
                try data.write(to: writeURL, options: .atomic)
            } catch {
                NSLog("[CloudSync] Failed to write \(writeURL.path): \(error)")
            }
        }
        if let coordinatorError {
            NSLog("[CloudSync] Failed to write \(url.path): \(coordinatorError)")
        }
    }

    nonisolated private static func writeLocal(_ data: Data, to url: URL) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            NSLog("[CloudSync] Failed to write \(url.path): \(error)")
        }
    }

    /// Derived from the hardware UUID, so a Mac set up from another Mac's backup
    /// (which copies UserDefaults and Application Support) still gets its own file.
    private static func makeDeviceId() -> String {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        defer { IOObjectRelease(service) }
        let hardwareUUID = (IORegistryEntryCreateCFProperty(service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String)
        let fallbackKey = "iCloudSyncDeviceId"
        let source: String
        if let hardwareUUID {
            source = hardwareUUID
        } else if let stored = UserDefaults.standard.string(forKey: fallbackKey) {
            source = stored
        } else {
            source = UUID().uuidString
            UserDefaults.standard.set(source, forKey: fallbackKey)
        }
        let digest = SHA256.hash(data: Data(("xNotes-sync-" + source).utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
