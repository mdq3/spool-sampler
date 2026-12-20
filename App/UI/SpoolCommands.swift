import SamplerCore
import SwiftUI

/// The menu bar's commands (macOS; the keyboard shortcuts list on an iPad): the transport and the tracks. File's
/// project items are each platform's own (App/iOS/ProjectCommands, App/Mac/FileCommands). The transport and track items have single keys (Space, R, S, 1–4): a menu's key fires even while a text
/// field is typed in, so they are off while the projects sheet (where a project is named) is up. The same keys, and
/// ← → and Esc, also come through `onPlainKey` (`AppModel.handleKey`), which sees them first and minds the sheet too.
struct SpoolCommands: Commands {
    let model: AppModel

    var body: some Commands {
        let typing = model.nav.projects != nil
        CommandMenu("Transport") {
            Button("Play / Pause") { _ = model.handleKey(.space) }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(typing)
            Button("Record") { _ = model.handleKey(.character("r")) }
                .keyboardShortcut("r", modifiers: [])
                .disabled(typing)
            Button("Stop") { _ = model.handleKey(.character("s")) }
                .keyboardShortcut("s", modifiers: [])
                .disabled(typing)
        }
        CommandMenu("Track") {
            ForEach(0..<CoreEngine.trackCount, id: \.self) { t in
                Button("Track \(t + 1)") { model.selectedTrack = t }
                    .keyboardShortcut(KeyEquivalent(Character("\(t + 1)")), modifiers: [])
                    .disabled(typing)
            }
        }
    }
}
