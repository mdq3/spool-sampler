import SwiftUI

/// The About window, in place of the standard About panel (which would show the licences in its credits box, and the
/// build number after the version): the icon, the name, the version, and a button to the Acknowledgements window.
struct AboutView: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 112, height: 112)
                .padding(.bottom, 10)
            Text(Self.info("CFBundleDisplayName") ?? "Spool")
                .font(.title2.weight(.semibold))
            Text("Version \(Self.info("CFBundleShortVersionString") ?? "")")
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .padding(.top, 4)
            Button("Acknowledgements…") { openWindow(id: AcknowledgementsView.windowID) }
                .padding(.top, 18)
        }
        .padding(.horizontal, 40)
        .padding(.top, 8)
        .padding(.bottom, 24)
        .frame(minWidth: 280)
    }

    static let windowID = "about"

    private static func info(_ key: String) -> String? {
        Bundle.main.object(forInfoDictionaryKey: key) as? String
    }
}

/// The open-source software Spool uses and its licences, from the same list as the iOS Settings page
/// (`Settings.bundle/Acknowledgements.plist`, bundled into the Mac app as a resource).
struct AcknowledgementsView: View {
    static let windowID = "acknowledgements"

    private let intro: String?
    private let entries: [Entry]

    init() {
        let items = Self.footerTexts()
        intro = items.first
        entries = items.dropFirst().map(Entry.init)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let intro {
                    Text(intro)
                        .foregroundStyle(.secondary)
                }
                ForEach(entries) { e in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(e.title)
                            .font(.headline)
                        if let url = e.url {
                            Link(url.absoluteString, destination: url)
                                .font(.callout)
                        }
                        Text(e.licence)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 4)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 260, idealWidth: 300, minHeight: 320, idealHeight: 480)
    }

    /// One project: its page (the first line, a URL) and its licence (the rest, its paragraphs' lines joined so it
    /// flows to the window's width rather than breaking where the original file did).
    private struct Entry: Identifiable {
        let title: String
        let url: URL?
        let licence: String
        var id: String { title + licence.prefix(40) }

        init(_ text: String) {
            let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let first = lines.first.map(String.init) ?? ""
            if let url = URL(string: first), url.scheme != nil {
                self.url = url
                title = url.lastPathComponent.split(separator: "-").map(\.capitalized).joined(separator: " ")
                licence = lines.count > 1 ? Self.reflowed(String(lines[1])) : ""
            } else {
                url = nil
                title = first
                licence = text
            }
        }

        /// Paragraphs (split at blank lines) with their line breaks made spaces.
        private static func reflowed(_ text: String) -> String {
            text.trimmingCharacters(in: .whitespacesAndNewlines)
                .components(separatedBy: "\n\n")
                .map { $0.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ") }
                .joined(separator: "\n\n")
        }
    }

    private static func footerTexts() -> [String] {
        guard let url = Bundle.main.url(forResource: "Acknowledgements", withExtension: "plist"),
              let plist = NSDictionary(contentsOf: url),
              let items = plist["PreferenceSpecifiers"] as? [[String: Any]] else { return [] }
        return items.compactMap { $0["FooterText"] as? String }
    }
}

/// The application menu's About item opens the About window.
struct AboutCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Spool") { openWindow(id: AboutView.windowID) }
        }
    }
}
