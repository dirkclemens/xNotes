# Repository Guidelines

## Project Structure & Module Organization
- `xNotes/` contains the macOS app source.
- `xNotes/Manager/` holds app-level services and state (e.g., `NotesManager`).
- `xNotes/Model/` contains data models and persistence payloads.
- `xNotes/View/` contains SwiftUI views.
- The Markdown editor comes from the Swift package [MarkdownEditorKit](https://github.com/dirkclemens/MarkdownEditorKit) (shared with MarkdownEditor). Fix editor bugs there, tag a new version and update the package in Xcode (File › Packages › Update to Latest Package Versions). `xNotes/MarkdownEditor/MarkdownEditorTheme+xNotes.swift` holds the xNotes additions ("System" theme, theme lookup).
- `xNotes/Transforms/` contains clipboard text transforms: built-ins, the JavaScript plugin loader, and `TransformRegistry`.
- `xNotes/Assets.xcassets/` stores app assets.

## Build, Test, and Development Commands
- Xcode: open `xNotes.xcodeproj` and run the `xNotes` scheme.
- CLI build (optional):
  ```sh
  xcodebuild -project xNotes.xcodeproj -scheme xNotes -configuration Debug build
  ```
- There is no automated test target in this repo.

## Coding Style & Naming Conventions
- Language: Swift (SwiftUI + AppKit).
- Indentation: 4 spaces, no tabs.
- Types use `PascalCase` (e.g., `NotesManager`), variables/functions use `camelCase`.
- Prefer small, focused methods in managers; keep UI logic inside views.
- No formatter or linter is configured; follow existing file style.
- UI text is localized (English source, German) in `xNotes/Localizable.xcstrings`. SwiftUI literals are picked up automatically; text passed around as `String` needs `String(localized:)`. Counts use plural variants in the catalog instead of `count == 1 ? … : …`. Transform group names stay English (plugins refer to them with `@group`) and are translated only where they are shown.

## Testing Guidelines
- No test framework is currently set up.
- If you add tests, keep them near the relevant module and document how to run them.

## Commit & Pull Request Guidelines
- No commit convention is enforced. Use short, imperative subject lines (e.g., “Add clipboard append menu”).
- PRs should include:
  - A brief summary of changes.
  - Screenshots or GIFs for UI changes.
  - Notes on any data or settings migrations.

## Data & Configuration Notes
- Notes and clipboard state are stored in `~/Library/Application Support/<bundle id>/tabs.json` (see `TabsFileStore`); older builds used `UserDefaults` and are migrated on first launch.
- Settings are stored in `UserDefaults` (`@AppStorage`).
- Clipboard transform plugins are `.js` files in `~/Library/Application Support/<bundle id>/Transforms/` (format: see the README seeded there and `JavaScriptTransformLoader`). New built-in transforms go into `BuiltinTransforms.all`; the context menu is generated from `TransformRegistry`.
- The target uses `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`; code that runs off the main thread must be marked `nonisolated`.
- Formatted versions (RTF/HTML) of clipboard entries live in `~/Library/Application Support/<bundle id>/ClipboardRichText/<item id>.<rtf|html>` (`ClipboardRichTextStore`); files of removed entries are deleted on save.
- Clipboard images live in `~/Library/Application Support/<bundle id>/ClipboardImages/<item id>.png` plus `-thumb.png` (`ClipboardImageStore`); they are not included in backups.
- iCloud sync (`xNotes/Sync/`, `CloudSyncManager`): note tabs and text expansions are synced through a folder (default `~/Library/Mobile Documents/com~apple~CloudDocs/xNotes/`), one `<device id>.json` per Mac (`SyncDeviceFile`). Merge rules live in `SyncCollection` (newest record wins, deletions are tombstones, kept 90 days). Local sync state: `sync-state.json` next to `tabs.json`. Changes to note or rule storage must call `CloudSyncManager.shared.localDataDidChange()` (done in `NotesManager.saveTabs()` and `TextExpansionStore.save()`). Synced settings are the allowlist in `SettingsSync.syncedKeys`; add new settings there unless they are Mac-specific. If you add synced fields, add them to `SyncedNote`/`SyncedExpansion` as optionals and keep decoding backward-compatible (older versions on the other Mac).
- Backups are JSON payloads (`AppBackup`). If you add fields, keep decoding backward-compatible.
