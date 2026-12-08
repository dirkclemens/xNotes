//
//  AppleExport.swift
//  xNotes
//
//  Saves a clipboard entry as a reminder (EventKit) or as a note in Apple Notes
//  (AppleScript – Notes has no API).
//

import AppKit
import EventKit

enum AppleExport {
    /// What goes into the reminder or note.
    struct Content: Equatable {
        let title: String
        /// Everything that doesn't fit into the title; empty if the title says it all.
        let details: String
        let url: URL?
    }

    private static let maxTitleLength = 200
    private static let eventStore = EKEventStore()

    /// Images have no text to save.
    static func content(for item: ClipboardItem) -> Content? {
        guard !item.isImageItem else { return nil }
        if let url = item.linkURL {
            return Content(title: item.linkTitle ?? url.absoluteString,
                           details: item.linkTitle == nil ? "" : url.absoluteString,
                           url: url)
        }
        // Files are listed by name, with their full paths below.
        let text = (item.isFileItem ? item.filePaths.joined(separator: "\n") : item.text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let heading = item.isFileItem ? item.fileURLs.map(\.lastPathComponent).joined(separator: ", ") : text
        let firstLine = heading.components(separatedBy: .newlines)[0].trimmingCharacters(in: .whitespaces)
        let title = firstLine.count > maxTitleLength ? firstLine.prefix(maxTitleLength) + "…" : firstLine
        return Content(title: title, details: title == text ? "" : text, url: nil)
    }

    // MARK: - Reminders

    static func addReminder(for item: ClipboardItem) async {
        guard let content = content(for: item) else { return }
        do {
            guard try await eventStore.requestFullAccessToReminders() else {
                showError(String(localized: "xNotes may not access Reminders. Allow it in System Settings ▸ Privacy & Security ▸ Reminders."))
                return
            }
            guard let list = eventStore.defaultCalendarForNewReminders() else {
                showError(String(localized: "There is no reminders list to add to."))
                return
            }
            let reminder = EKReminder(eventStore: eventStore)
            reminder.calendar = list
            reminder.title = content.title
            reminder.notes = content.details.isEmpty ? nil : content.details
            reminder.url = content.url
            try eventStore.save(reminder, commit: true)
            TransformRegistry.shared.show(String(localized: "Added to the reminders list “\(list.title)”."))
        } catch {
            showError(String(localized: "Couldn't add the reminder: \(error.localizedDescription)"))
        }
    }

    // MARK: - Notes

    /// The text is handed over as a parameter, so nothing in it is run as AppleScript.
    static let noteScript = """
    on addNote(noteBody)
        tell application "Notes" to make new note with properties {body:noteBody}
    end addNote
    """

    /// Notes takes HTML and uses the first line as the note's name.
    static func noteHTML(for content: Content) -> String {
        func escape(_ string: String) -> String {
            string.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
        }
        func line(_ string: String) -> String {
            string.isEmpty ? "<div><br></div>" : "<div>\(escape(string))</div>"
        }
        if let url = content.url {
            let link = "<div><a href=\"\(escape(url.absoluteString))\">\(escape(url.absoluteString))</a></div>"
            return content.details.isEmpty ? link : line(content.title) + link
        }
        // Without a link the details hold the whole text, including the title line.
        let text = content.details.isEmpty ? content.title : content.details
        return text.components(separatedBy: .newlines).map(line).joined()
    }

    static func addNote(for item: ClipboardItem) {
        guard let content = content(for: item), let script = NSAppleScript(source: noteScript) else { return }

        // Call the handler `addNote` with the HTML as its only argument.
        let arguments = NSAppleEventDescriptor.list()
        arguments.insert(NSAppleEventDescriptor(string: noteHTML(for: content)), at: 1)
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(0x61736372), // 'ascr'
            eventID: AEEventID(0x70736272),       // 'psbr': call a subroutine
            targetDescriptor: nil,
            returnID: AEReturnID(-1),             // kAutoGenerateReturnID
            transactionID: AETransactionID(0)
        )
        event.setDescriptor(NSAppleEventDescriptor(string: "addnote"), forKeyword: AEKeyword(0x736E616D)) // 'snam'
        event.setDescriptor(arguments, forKeyword: AEKeyword(0x2D2D2D2D)) // '----'

        var error: NSDictionary?
        script.executeAppleEvent(event, error: &error)
        guard let error else {
            TransformRegistry.shared.show(String(localized: "Added to Notes."))
            return
        }
        if error[NSAppleScript.errorNumber] as? Int == -1743 { // errAEEventNotPermitted
            showError(String(localized: "xNotes may not control Notes. Allow it in System Settings ▸ Privacy & Security ▸ Automation."))
        } else {
            let message = error[NSAppleScript.errorMessage] as? String ?? "?"
            showError(String(localized: "Couldn't add the note: \(message)"))
        }
    }

    private static func showError(_ message: String) {
        NSSound.beep()
        TransformRegistry.shared.show(message, isError: true)
    }
}
