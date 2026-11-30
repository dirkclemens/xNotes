import AboutKit
import Foundation

extension AboutConfiguration {
    /// Contents of the “About xNotes” window (AboutKit).
    static let app = AboutConfiguration(
        tagline: "Notes and clipboard in the menu bar – with text snippets, search and sync between your Macs.",
        links: [
            .sourceCode(URL(string: "https://github.com/dirkclemens/xNotes")!),
            .website(URL(string: "https://www.adcore.de/public/xNotes/landing.html")!),
            .feedback(URL(string: "https://github.com/dirkclemens/xNotes/issues")!)
        ],
        license: "PolyForm Noncommercial 1.0.0",
        publisher: "adcore.de",
        copyright: "© 2026 Dirk Clemens"
    )
}
