import Foundation
import SamplerCore
import Testing
@testable import Spool

/// The iCloud side of projects, against plain folders standing in for the device's and iCloud's (the simulator and
/// test host aren't signed in to iCloud): the device's projects brought in, placeholders listed, device notes kept
/// apart.
@MainActor
@Suite struct ICloudProjectTests {
    private func folder(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("spool-\(name)-\(UUID().uuidString)", isDirectory: true)
    }

    /// The phone's projects are copied into iCloud (a taken name numbered), the originals set aside, not deleted,
    /// and the project open last reopens from its iCloud copy.
    @Test func devicesProjectsAreBroughtIntoICloud() async throws {
        let local = ProjectStore(directory: folder("local"))
        let notes = folder("notes")
        let cloud = ProjectStore(directory: folder("cloud"), stateDirectory: notes, isInICloud: true)
        let aside = folder("aside")
        let m = AppModel.offline(projectStore: local)
        m.set(SC_P_LEVEL, 0.4, track: 1)
        try await m.saveProject(name: "Jam", asNew: true)
        try await m.saveProject(name: "Other", asNew: true)
        try await m.loadProject(try #require(local.list().first { $0.name == "Jam" })) // Jam is the one open last
        // A project of the same name already in iCloud (saved from another device).
        try local.save(m.snapshot(name: "Jam"), samples: [nil, nil, nil, nil], sampleRate: m.core.sampleRate,
                       to: cloud.newLocation(named: "Jam"))
        // The device's notes move with it: the cloud store reads them from `notes`.
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: local.directory.appendingPathComponent(".last-open"),
                                         to: notes.appendingPathComponent(".last-open"))

        let copies = cloud.bringIn(from: local, keepingOriginalsIn: aside)
        #expect(copies.count == 2)
        #expect(Set(cloud.list().map(\.name)) == ["Jam", "Jam 2", "Other"])
        #expect(local.list().isEmpty)
        #expect(Set(ProjectStore(directory: aside).list().map(\.name)) == ["Jam", "Other"]) // kept, not deleted
        #expect(cloud.bringIn(from: local, keepingOriginalsIn: aside).isEmpty) // once only

        let b = AppModel.offline(projectStore: cloud)
        await b.reopenLastProject()
        #expect(b.projectName == "Jam 2")
        #expect(b.currentProject?.id.deletingLastPathComponent().lastPathComponent == cloud.directory.lastPathComponent)
        #expect(approxEqual(b.value(SC_P_LEVEL, track: 1), 0.4))
    }

    /// A project in iCloud not on the device yet (iOS's `.Name.spool.icloud`) is listed by its name, as not downloaded,
    /// and its name counts as taken.
    @Test func placeholdersAreListed() throws {
        let store = ProjectStore(directory: folder("cloud"), isInICloud: true)
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        try Data().write(to: store.directory.appendingPathComponent(".Far Away.spool.icloud"))
        try Data().write(to: store.directory.appendingPathComponent(".notes.txt.icloud")) // not a project

        let listed = store.list()
        #expect(listed.map(\.name) == ["Far Away"])
        #expect(listed.first?.isDownloaded == false)
        #expect(listed.first?.id.lastPathComponent == "Far Away.spool")
        #expect(store.newLocation(named: "Far Away").lastPathComponent == "Far Away 2.spool")
        #expect(ProjectStore.placeholder(for: store.directory.appendingPathComponent("A.spool")).lastPathComponent
                == ".A.spool.icloud")
    }

    /// The project open last and the recent projects are bookmarks for this device: kept in its own folder, never
    /// beside the projects in iCloud.
    @Test func deviceNotesStayOutOfICloud() async throws {
        let notes = folder("notes")
        let cloud = ProjectStore(directory: folder("cloud"), stateDirectory: notes, isInICloud: true)
        let m = AppModel.offline(projectStore: cloud)
        try await m.saveProject(name: "Synced", asNew: true)
        let inCloud = try FileManager.default.contentsOfDirectory(atPath: cloud.directory.path)
        #expect(inCloud == ["Synced.spool"])
        #expect(FileManager.default.fileExists(atPath: notes.appendingPathComponent(".last-open").path))
        #expect(cloud.lastOpened.map { ProjectInfo(id: $0, name: "", modified: .now).id } == m.currentProject?.id)
    }
}
