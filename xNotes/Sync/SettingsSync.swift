//
//  SettingsSync.swift
//  xNotes
//
//  The settings that are synced between Macs. Settings that belong to one Mac
//  (global hotkey, Dock icon, panel position and pin, text expansion on/off, which
//  needs that Mac's permissions, the sync settings themselves) stay local.
//

import Foundation
import CryptoKit

nonisolated enum SettingValue: Codable, Equatable, Sendable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
}

nonisolated struct SyncedSetting: Codable, Equatable, Sendable {
    var key: String
    var value: SettingValue
}

enum SettingsSync {
    private enum Kind {
        case bool, int, double, string
    }

    private static let syncedKeys: [(key: String, kind: Kind)] = [
        // Editor
        ("editorFontName", .string),
        ("editorFontSize", .double),
        ("editorTheme", .string),
        ("editorShowsLineNumbers", .bool),
        // Tabs
        ("tabAutoDeleteDays", .int),
        ("tabRainbowBorder", .bool),
        // Clipboard
        ("clipboardMaxItems", .int),
        ("clipboardLineLimit", .int),
        (ClipboardRowMetrics.fontSizeKey, .double),
        ("clipboardShowsScrollBar", .bool),
        (AppDelegate.statusMenuClipboardCountKey, .int),
        (NotesManager.clipboardCleanLinksKey, .bool),
        (NotesManager.clipboardSaveImagesKey, .bool),
        (NotesManager.clipboardSaveSensitiveKey, .bool),
        ("pasteAsPlainText", .bool),
        ("pasteNormalizeLF", .bool),
        ("pasteTrimTrailingWhitespace", .bool),
    ]

    private static let syncedKeyNames = Set(syncedKeys.map(\.key))

    /// Stable record id per setting, the same on every Mac.
    static func id(for key: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data(("xNotes-setting-" + key).utf8)))
        return UUID(uuid: (
            digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
            digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]
        ))
    }

    /// The synced settings this Mac has set (unset ones use their defaults).
    /// Settings this version doesn't know (from a newer xNotes on another Mac) are passed
    /// through from `known`, so they aren't taken for deleted.
    static func localItems(keeping known: [(id: UUID, payload: SyncedSetting)]) -> [(id: UUID, payload: SyncedSetting)] {
        let defaults = UserDefaults.standard
        var items: [(id: UUID, payload: SyncedSetting)] = syncedKeys.compactMap { key, kind in
            guard let value = read(key, kind: kind, from: defaults) else { return nil }
            return (id(for: key), SyncedSetting(key: key, value: value))
        }
        items += known.filter { !syncedKeyNames.contains($0.payload.key) }
        return items.sorted { $0.payload.key < $1.payload.key }
    }

    /// Writes the synced settings into UserDefaults; settings missing there go back to their default.
    static func apply(_ items: [(id: UUID, payload: SyncedSetting)]) {
        let defaults = UserDefaults.standard
        let values = Dictionary(items.map { ($0.payload.key, $0.payload.value) }, uniquingKeysWith: { first, _ in first })
        for (key, kind) in syncedKeys {
            let current = read(key, kind: kind, from: defaults)
            guard let value = values[key] else {
                if current != nil { defaults.removeObject(forKey: key) }
                continue
            }
            guard value != current else { continue }
            switch value {
            case .bool(let v): defaults.set(v, forKey: key)
            case .int(let v): defaults.set(v, forKey: key)
            case .double(let v): defaults.set(v, forKey: key)
            case .string(let v): defaults.set(v, forKey: key)
            }
        }
    }

    private static func read(_ key: String, kind: Kind, from defaults: UserDefaults) -> SettingValue? {
        guard let object = defaults.object(forKey: key) else { return nil }
        switch kind {
        case .bool: return (object as? Bool).map(SettingValue.bool)
        case .int: return (object as? Int).map(SettingValue.int)
        case .double: return (object as? Double).map(SettingValue.double)
        case .string: return (object as? String).map(SettingValue.string)
        }
    }
}
