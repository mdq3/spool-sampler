import SwiftUI
import CoreTransferable
import UniformTypeIdentifiers

extension UTType {
    /// A Spool project (`ProjectStore.typeIdentifier`, declared in Info.plist).
    static let spoolProject = UTType(exportedAs: ProjectStore.typeIdentifier)
    /// A project as one file to send (`ProjectStore.archiveTypeIdentifier`).
    static let spoolArchive = UTType(exportedAs: ProjectStore.archiveTypeIdentifier)
}

/// A saved project shared as one `.spoolz` (a `ShareLink`'s item: AirDrop, mail, messages, Files…), made only once a
/// way to send it is picked.
struct SharedProject: Transferable {
    let url: URL

    var name: String { ProjectStore.name(of: url) }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .spoolArchive) { project in
            SentTransferredFile(try ProjectStore.makeArchive(of: project.url))
        }
        .suggestedFileName { "\($0.name).\(ProjectStore.archiveExtension)" }
    }

    /// The share sheet's header: the project's name beside the .spoolz document icon (the Assets image matches the
    /// icons declared for the type, App/iOS/DocumentIcons and App/Mac/SpoolArchive.icns).
    static func preview(_ name: String) -> SharePreview<Image, Never> {
        SharePreview(name, image: Image("SharedProject"))
    }
}
