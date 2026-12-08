//
//  xNotesApp.swift
//  xNotes
//

import SwiftUI
import UpdateKit

@main
struct xNotesApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    init() {
        let showDockIcon = UserDefaults.standard.bool(forKey: "showDockIcon")
        DockIconManager.apply(showDockIcon: showDockIcon)
        Updater.shared.start(.app)
    }
    
    var body: some Scene {
        Settings {
            SettingsView()
                .environmentObject(TextExpansionStore.shared)
                .environmentObject(appDelegate.notesManager)
        }
    }
}

