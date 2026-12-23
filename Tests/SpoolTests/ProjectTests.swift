import Foundation
import SamplerCore
import Testing
@testable import Spool

/// Saving, loading and deleting projects (all four tapes + every param).
@MainActor
@Suite struct ProjectTests {
    /// A tape as saved and loaded again: 24-bit Apple Lossless, so the same within 24-bit rounding.
    private func sameTape(_ a: SampleClip?, _ b: SampleClip) -> Bool {
        guard let a, a.left.count == b.left.count, a.right.count == b.right.count else { return false }
        let scale = max(1, b.left.map(abs).max() ?? 0, b.right.map(abs).max() ?? 0)
        return zip(a.left + a.right, b.left + b.right).allSatisfy { abs($0 - $1) <= 2e-7 * scale }
    }

    /// Tapes are saved as 24-bit Apple Lossless (far smaller than the 32-bit float they are), loading the same within
    /// 24-bit rounding, and a tape louder than full scale is scaled to fit and back.
    @Test func tapesAreSavedLosslessAndSmall() async throws {
        let store = tempStore()
        let a = AppModel.offline(projectStore: store)
        a.recordSine(track: 0, seconds: 1)
        let quiet = try #require(a.core.copySample(track: 0))
        let loud = SampleClip(left: quiet.left.map { $0 * 6 }, right: quiet.right.map { $0 * 6 })
        #expect(a.core.pasteSample(loud, track: 2))
        a.settle()
        try await a.saveProject(name: "Small", asNew: true)
        let url = try #require(a.currentProject).id
        let file = url.appendingPathComponent("track1.caf")
        let bytes = try #require(try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int)
        #expect(bytes < quiet.left.count * 2 * 4 / 2) // under half the float size (a sine packs much smaller still)

        let b = AppModel.offline(projectStore: store)
        try await b.loadProject(try #require(store.list().first))
        for _ in 0..<4 { b.settle() }
        #expect(sameTape(b.core.copySample(track: 0), quiet))
        #expect(sameTape(b.core.copySample(track: 2), loud))
    }

    private func tempStore() -> ProjectStore {
        ProjectStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("spool-projects-\(UUID().uuidString)", isDirectory: true))
    }

    /// Each project is a `Name.spool` package named as the project is; a second of the same name is numbered, and a
    /// name is made fit for a file.
    @Test func projectsAreSpoolPackagesNamedByTheirName() async throws {
        let store = tempStore()
        let m = AppModel.offline(projectStore: store)
        try await m.saveProject(name: "Jam", asNew: true)
        let first = try #require(m.currentProject)
        #expect(first.id.lastPathComponent == "Jam.spool")
        #expect(FileManager.default.fileExists(atPath: first.id.appendingPathComponent("project.json").path))
        try await m.saveProject(name: "Jam", asNew: true)
        #expect(m.currentProject?.id.lastPathComponent == "Jam 2.spool")
        #expect(m.currentProject?.name == "Jam 2")
        try await m.saveProject() // over the open one: no third file
        #expect(store.list().count == 2)

        #expect(ProjectStore.fileName("a/b:c") == "a-b-c")
        #expect(ProjectStore.fileName("  .hidden ") == "hidden")
        #expect(ProjectStore.fileName("   ") == "Untitled")
    }

    /// A project renamed in Finder (or Files) is listed, and loads, under its new name.
    @Test func theFileNameIsTheProjectsName() async throws {
        let store = tempStore()
        let m = AppModel.offline(projectStore: store)
        try await m.saveProject(name: "Draft", asNew: true)
        let old = try #require(m.currentProject).id
        let renamed = old.deletingLastPathComponent().appendingPathComponent("Final.spool")
        try FileManager.default.moveItem(at: old, to: renamed)
        let listed = try #require(store.list().first)
        #expect(listed.name == "Final")
        try await m.loadProject(listed)
        #expect(m.projectName == "Final")
    }

    /// Projects saved before packages (folders named by a UUID) are moved into `Name.spool` once, and the one open
    /// last is still reopened.
    @Test func olderProjectFoldersAreMovedIntoPackages() async throws {
        let store = tempStore()
        let m = AppModel.offline(projectStore: store)
        m.set(SC_P_LEVEL, 0.35, track: 0)
        let data = m.snapshot(name: "Legacy")
        let uuid = UUID().uuidString
        let old = store.directory.appendingPathComponent(uuid, isDirectory: true)
        try store.save(data, samples: [nil, nil, nil, nil], sampleRate: m.core.sampleRate, to: old)
        try uuid.write(to: store.directory.appendingPathComponent(".last-open"), atomically: true, encoding: .utf8)

        let listed = try #require(store.list().first)
        #expect(listed.id.lastPathComponent == "Legacy.spool")
        #expect(!FileManager.default.fileExists(atPath: old.path))
        let b = AppModel.offline(projectStore: store)
        await b.reopenLastProject()
        #expect(b.projectName == "Legacy")
        #expect(approxEqual(b.value(SC_P_LEVEL, track: 0), 0.35))
    }

    /// The Mac's Save and Open dialogs: a project saved anywhere, named as its file, opened from there, remembered (by
    /// bookmark) as the one to reopen, and listed first in the recent projects.
    @Test func projectsSaveAndOpenAnywhere() async throws {
        let store = tempStore()
        let elsewhere = FileManager.default.temporaryDirectory
            .appendingPathComponent("spool-elsewhere-\(UUID().uuidString)", isDirectory: true)
        let url = elsewhere.appendingPathComponent("Song.spool", isDirectory: true)
        let a = AppModel.offline(projectStore: store)
        a.set(SC_P_LEVEL, 0.3, track: 2)
        try await a.saveProject(to: url)
        #expect(a.projectName == "Song")
        #expect(store.list().isEmpty) // not in the app's own folder
        #expect(store.recent.first?.standardizedFileURL.path == url.standardizedFileURL.path)
        a.set(SC_P_LEVEL, 0.6, track: 2)
        try await a.saveProject() // over the same file
        #expect(FileManager.default.fileExists(atPath: url.appendingPathComponent("project.json").path))

        let b = AppModel.offline(projectStore: store)
        await b.reopenLastProject()
        #expect(b.projectName == "Song")
        #expect(approxEqual(b.value(SC_P_LEVEL, track: 2), 0.6))

        let c = AppModel.offline(projectStore: store)
        try await c.openProject(at: url)
        #expect(c.currentProject?.id == b.currentProject?.id)
        store.clearRecent()
        #expect(store.recent.isEmpty)
    }

    /// A `.spool` handed to the iPhone (Files, AirDrop: a copy in Documents/Inbox) is brought into the projects folder,
    /// the handed copy cleared, and loaded; with work that would be lost it goes to the projects sheet, which asks.
    @Test func handedProjectIsBroughtInAndOpened() async throws {
        let store = tempStore()
        let maker = AppModel.offline(projectStore: tempStore())
        maker.set(SC_P_LEVEL, 0.45, track: 3)
        let inbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("spool-inbox-\(UUID().uuidString)/Inbox", isDirectory: true)
        let handed = inbox.appendingPathComponent("Shared.spool", isDirectory: true)
        try await maker.saveProject(to: handed)

        let m = AppModel.offline(projectStore: store)
        m.settle()
        await m.openHandedFile(handed)
        #expect(m.projectName == "Shared")
        #expect(approxEqual(m.value(SC_P_LEVEL, track: 3), 0.45))
        #expect(store.list().map(\.name) == ["Shared"])
        #expect(!FileManager.default.fileExists(atPath: handed.path))

        // Again, with something unsaved: kept as "Shared 2" and offered in the sheet, not loaded over the work.
        try await maker.saveProject(to: handed)
        m.set(SC_P_LEVEL, 0.1, track: 0)
        await m.openHandedFile(handed)
        guard case .open(let offered) = m.nav.projects else { Issue.record("not offered"); return }
        #expect(offered.name == "Shared 2")
        #expect(approxEqual(m.value(SC_P_LEVEL, track: 0), 0.1))
    }

    /// A project shared as a `.spoolz` (one file) arrives whole: on the iPhone brought into the projects folder and
    /// opened; on the Mac opened as an untitled project named as it was, unsaved until it is saved somewhere.
    @Test func sharedArchiveOpensOnBothPlatforms() async throws {
        let maker = AppModel.offline(projectStore: tempStore())
        maker.recordSine(track: 1)
        maker.set(SC_P_LEVEL, 0.55, track: 1)
        try await maker.saveProject(name: "Gift", asNew: true)
        let tape = try #require(maker.core.copySample(track: 1))
        let archive = try ProjectStore.makeArchive(of: try #require(maker.currentProject).id)
        #expect(archive.lastPathComponent == "Gift.spoolz")

        let phone = AppModel.offline(projectStore: tempStore())
        phone.settle()
        await phone.openHandedFile(archive)
        for _ in 0..<4 { phone.settle() }
        #expect(phone.projectName == "Gift")
        #expect(phone.projectStore.list().map(\.name) == ["Gift"])
        #expect(approxEqual(phone.value(SC_P_LEVEL, track: 1), 0.55))
        #expect(sameTape(phone.core.copySample(track: 1), tape))

        let mac = AppModel.offline(projectStore: tempStore())
        mac.settle()
        try await mac.openArchive(archive)
        for _ in 0..<4 { mac.settle() }
        #expect(mac.currentProject == nil)
        #expect(mac.displayName == "Gift")
        #expect(mac.unsavedWork != nil)
        #expect(sameTape(mac.core.copySample(track: 1), tape))
        mac.newProject()
        #expect(mac.displayName == "Untitled")
    }

    /// The edited flag (the Mac's dot) follows the settings and the tapes without copying them all the time: on for a
    /// change, off once saved, and off again for a take cleared away.
    @Test func editedFollowsChangesCheaply() async throws {
        let store = tempStore()
        let m = AppModel.offline(projectStore: store)
        m.settle()
        func check() { for _ in 0..<16 { m.tick() } }
        check()
        #expect(!m.isEdited)
        m.set(SC_P_LEVEL, 0.2, track: 0)
        check()
        #expect(m.isEdited)
        try await m.saveProject(name: "Dot", asNew: true)
        check()
        #expect(!m.isEdited)

        m.recordSine(track: 1)
        check()
        #expect(m.isEdited)
        m.command(SC_CMD_CLEAR, track: 1)
        m.settle()
        check()
        #expect(!m.isEdited) // back as saved: an empty track
        m.recordSine(track: 1)
        try await m.saveProject()
        check()
        #expect(!m.isEdited)

        // A loaded project's tapes land after the load: still unedited once they have.
        let b = AppModel.offline(projectStore: store)
        try await b.loadProject(try #require(store.list().first))
        for _ in 0..<4 { b.settle() }
        for _ in 0..<16 { b.tick() }
        #expect(!b.isEdited)
    }

    /// What closing the app would lose (the Mac's save prompt): nothing, a new project's work, or the open one's changes.
    @Test func unsavedWorkSaysWhatWouldBeLost() async throws {
        let m = AppModel.offline(projectStore: tempStore())
        #expect(m.unsavedWork == nil) // an untouched new project
        m.recordSine(track: 0, seconds: 0.2)
        #expect(m.unsavedWork == .newProject)
        try await m.saveProject(name: "Jam", asNew: true)
        #expect(m.unsavedWork == nil)
        m.set(SC_P_LEVEL, 0.3)
        #expect(m.unsavedWork == .changes(projectName: "Jam"))
        try await m.saveProject()
        #expect(m.unsavedWork == nil)
    }

    /// `data` as projects were saved before choices and the chain were saved by name too.
    private static func older(_ data: ProjectData) -> ProjectData {
        var d = data
        d.globalChoices = nil
        for t in d.tracks.indices {
            d.tracks[t].choices = nil
            d.tracks[t].fxChain = nil
        }
        return d
    }

    /// Loads queue their pastes one at a time: render until all have landed.
    private func settleLoad(_ m: AppModel) {
        for _ in 0..<10 { m.settle() }
        #expect(m.pendingPastes.isEmpty)
        #expect(!m.core.pastePending)
    }

    @Test func paramNamesAreUnique() {
        let m = AppModel.offline(projectStore: tempStore())
        let names = m.specs.map(\.name)
        #expect(Set(names).count == names.count)
    }

    @Test func roundTripRestoresSamplesAndParams() async throws {
        let store = tempStore()
        let a = AppModel.offline(projectStore: store)
        a.recordSine(track: 0, seconds: 0.3)
        a.recordSine(track: 2, seconds: 0.5, amp: 0.25)
        a.set(SC_P_SPEED, 0.5, track: 0)
        a.set(SC_P_END, 0.7, track: 2)
        a.set(SC_P_LEVEL, 0.4, track: 3)
        a.set(SC_P_MODE, Float(SC_MODE_GRAIN.rawValue), track: 1)
        a.set(sc_mod_param(1, SC_MOD_DEST), 3, track: 1)
        a.set(sc_mod_param(3, SC_MOD_TYPE), 1, track: 1)
        a.set(sc_mod_param(3, SC_MOD_TRIGGER), Float(SC_ENV_LEVEL.rawValue), track: 1)
        a.set(sc_mod_param(3, SC_MOD_THRESH), -12, track: 1)
        a.set(sc_mod_param(3, SC_MOD_ENV_DEPTH), -0.75, track: 1)
        a.set(sc_mod_param(2, SC_MOD_TYPE), Float(SC_MOD_TYPE_SEQ.rawValue), track: 1)
        a.set(sc_mod_param(2, SC_MOD_SEQ_TRIGGER), Float(SC_ENV_CLOCK.rawValue), track: 1)
        for (k, p) in AppModel.seqStepParams(slot: 2).enumerated() { a.set(p, Float(k % 5) / 4 - 0.5, track: 1) }
        a.set(SC_P_FX_ORDER, 123, track: 2)
        a.set(SC_G_REVERB_DECAY, 0.9)
        a.set(SC_G_MASTER, 0.6)
        try await a.saveProject(name: "Tape study", asNew: true)
        #expect(a.projects.map(\.name) == ["Tape study"])
        #expect(a.projectName == "Tape study")
        let tape0 = try #require(a.core.copySample(track: 0))
        let tape2 = try #require(a.core.copySample(track: 2))

        // A fresh model with different work loaded over it.
        let b = AppModel.offline(projectStore: store)
        b.recordSine(track: 1)
        b.command(SC_CMD_RECORD, track: 3)
        b.render(seconds: 0.1) // track 3 still recording when the project loads
        b.set(SC_P_SPEED, 1.5, track: 0)
        #expect(b.projects.count == 1)
        try await b.loadProject(b.projects[0])
        settleLoad(b)

        #expect(sameTape(b.core.copySample(track: 0), tape0))
        #expect(sameTape(b.core.copySample(track: 2), tape2))
        #expect(b.status(0) == SC_TRACK_STOPPED)
        #expect(b.status(2) == SC_TRACK_STOPPED)
        #expect(b.status(1) == SC_TRACK_EMPTY)
        #expect(b.envTrigger(slot: 3, track: 1) == SC_ENV_LEVEL)
        #expect(b.value(sc_mod_param(3, SC_MOD_THRESH), track: 1) == -12)
        #expect(b.value(sc_mod_param(3, SC_MOD_ENV_DEPTH), track: 1) == -0.75)
        #expect(b.envTrigger(slot: 3, track: 0) == nil)
        #expect(b.seqTrigger(slot: 2, track: 1) == SC_ENV_CLOCK)
        #expect(b.value(AppModel.seqStepParams(slot: 2)[3], track: 1) == 0.25)
        #expect(b.status(3) == SC_TRACK_EMPTY)
        for t in 0..<CoreEngine.trackCount {
            for i in 0..<CoreEngine.paramCount {
                let p = SCParamID(rawValue: UInt32(i))
                #expect(b.value(p, track: t) == a.value(p, track: t), "\(b.spec(p).name) on track \(t + 1)")
            }
        }
        #expect(b.projectName == "Tape study")
    }

    /// A project saved before the ON switches: effects and LFOs come back on where their MIX / DEPTH (and, for an LFO,
    /// destination) made them sound, off elsewhere, with every amount as saved.
    @Test func olderProjectsGetSwitchesThatKeepTheirSound() async throws {
        let store = tempStore()
        let a = AppModel.offline(projectStore: store)
        for t in 0..<CoreEngine.trackCount {
            for fx in SCInsert.all { a.set(fx.mixParam, 0, track: t) }
            for slot in 0..<Int32(SC_NUM_MODS) { a.set(sc_mod_param(slot, SC_MOD_DEPTH), 0, track: t) }
        }
        a.set(SC_P_CRUSH_MIX, 0.7, track: 1)
        a.set(sc_mod_param(0, SC_MOD_DEPTH), 0.5, track: 1)
        a.set(sc_mod_param(0, SC_MOD_DEST), 3, track: 1)
        a.set(sc_mod_param(1, SC_MOD_DEPTH), 0.3, track: 1) // depth, but no destination: silent then
        try await a.saveProject(name: "Old", asNew: true)

        // Rewrite the file as the older app saved it: no ON switches, "" for no destination (and nothing by label).
        let id = try #require(a.currentProject?.id)
        let url = id.appendingPathComponent("project.json")
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json["globalChoices"] = nil
        var tracks = try #require(json["tracks"] as? [[String: Any]])
        for t in tracks.indices {
            tracks[t]["choices"] = nil
            tracks[t]["fxChain"] = nil
            var params = try #require(tracks[t]["params"] as? [String: Double])
            for key in params.keys where key.hasSuffix(" On") { params[key] = nil }
            tracks[t]["params"] = params
            var dests = try #require(tracks[t]["modDestinations"] as? [String])
            for slot in dests.indices where !(t == 1 && slot == 0) { dests[slot] = "" }
            tracks[t]["modDestinations"] = dests
        }
        json["tracks"] = tracks
        try JSONSerialization.data(withJSONObject: json).write(to: url)

        let b = AppModel.offline(projectStore: store)
        for fx in SCInsert.all { b.set(fx.onParam, 1, track: 1) }
        try await b.loadProject(try #require(b.projects.first))
        settleLoad(b)
        #expect(b.value(SC_P_CRUSH_ON, track: 1) == 1)
        #expect(b.value(SC_P_CRUSH_MIX, track: 1) == 0.7)
        #expect(b.value(SC_P_RING_ON, track: 1) == 0)
        #expect(b.value(SC_P_RING_MIX, track: 1) == 0) // kept, not the new default
        #expect(b.value(sc_mod_param(0, SC_MOD_ON), track: 1) == 1)
        #expect(b.value(sc_mod_param(0, SC_MOD_DEST), track: 1) == 3)
        #expect(b.value(sc_mod_param(1, SC_MOD_ON), track: 1) == 0)
        #expect(b.value(sc_mod_param(1, SC_MOD_DEPTH), track: 1) == 0.3)
        #expect(b.value(sc_mod_param(1, SC_MOD_DEST), track: 1) == 1) // none became the first destination
        #expect(b.value(sc_mod_param(2, SC_MOD_ON), track: 0) == 0)
        #expect(b.value(SC_P_FILTER_ON, track: 3) == 0)
    }

    /// An LFO saved aimed at a param since removed (SCAN) loads switched off, not on the first destination.
    @Test func lfoOnRemovedParamLoadsOff() async throws {
        let store = tempStore()
        let a = AppModel.offline(projectStore: store)
        a.set(sc_mod_param(2, SC_MOD_ON), 1, track: 0)
        a.set(sc_mod_param(2, SC_MOD_DEPTH), 0.5, track: 0)
        a.set(sc_mod_param(3, SC_MOD_ON), 1, track: 0)
        a.set(sc_mod_param(3, SC_MOD_DEPTH), 0.5, track: 0)
        a.set(sc_mod_param(3, SC_MOD_DEST), 3, track: 0)
        try await a.saveProject(name: "Scan", asNew: true)

        let id = try #require(a.currentProject?.id)
        let url = id.appendingPathComponent("project.json")
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var tracks = try #require(json["tracks"] as? [[String: Any]])
        var dests = try #require(tracks[0]["modDestinations"] as? [String])
        dests[2] = "Scan"
        tracks[0]["modDestinations"] = dests
        json["tracks"] = tracks
        try JSONSerialization.data(withJSONObject: json).write(to: url)

        let b = AppModel.offline(projectStore: store)
        try await b.loadProject(try #require(b.projects.first))
        settleLoad(b)
        #expect(b.value(sc_mod_param(2, SC_MOD_ON), track: 0) == 0)
        #expect(b.value(sc_mod_param(2, SC_MOD_DEPTH), track: 0) == 0.5)
        #expect(b.value(sc_mod_param(3, SC_MOD_ON), track: 0) == 1)
        #expect(b.value(sc_mod_param(3, SC_MOD_DEST), track: 0) == 3)
    }

    @Test func reopenedProjectPlaysFromStartCaliper() async throws {
        let store = tempStore()
        let a = AppModel.offline(projectStore: store)
        a.recordSine(track: 0, seconds: 1)
        a.set(SC_P_START, 0.5, track: 0)
        a.settle()
        try await a.saveProject(name: "Calipers", asNew: true)

        // Like a fresh launch: a new model reopens the last project, then PLAY.
        // The audio is running before the load, so the calipers are current when the tape lands.
        let b = AppModel.offline(projectStore: store)
        b.settle()
        await b.reopenLastProject()
        settleLoad(b)
        #expect(b.status(0) == SC_TRACK_STOPPED)
        b.command(SC_CMD_PLAY, track: 0)
        b.render(seconds: 0.05)
        let p = b.states[0].playhead
        #expect(p >= 0.5 && p < 0.6, "playhead \(p)")
    }

    @Test func saveOverwritesCurrentAndSaveAsNewAdds() async throws {
        let m = AppModel.offline(projectStore: tempStore())
        m.recordSine(track: 0)
        try await m.saveProject(name: "One", asNew: true)
        let first = try #require(m.currentProject)
        m.set(SC_P_LEVEL, 0.3, track: 0)
        try await m.saveProject()
        #expect(m.projects.count == 1)
        #expect(m.currentProject?.id == first.id)

        try await m.saveProject(name: "Two", asNew: true)
        #expect(Set(m.projects.map(\.name)) == ["One", "Two"])
        #expect(m.projects.first?.name == "Two") // most recent first

        // The overwrite kept the later level.
        m.set(SC_P_LEVEL, 1, track: 0)
        try await m.loadProject(try #require(m.projects.first { $0.name == "One" }))
        settleLoad(m)
        #expect(approxEqual(m.value(SC_P_LEVEL, track: 0), 0.3))
    }

    @Test func savesInTheSameSecondListNewestFirst() async throws {
        let m = AppModel.offline(projectStore: tempStore())
        for name in ["A", "B", "C", "D"] { try await m.saveProject(name: name, asNew: true) }
        #expect(m.projects.map(\.name) == ["D", "C", "B", "A"])
    }

    @Test func readsDatesSavedWithoutFractionsOfASecond() async throws {
        let store = tempStore()
        let m = AppModel.offline(projectStore: store)
        try await m.saveProject(name: "Old", asNew: true)
        let id = try #require(m.currentProject?.id)
        let file = id.appendingPathComponent("project.json")
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        json["modified"] = "2026-01-02T03:04:05Z"
        try JSONSerialization.data(withJSONObject: json).write(to: file)

        let listed = try #require(store.list().first)
        #expect(listed.name == "Old")
        #expect(listed.modified == Date(timeIntervalSince1970: 1_767_323_045))
    }

    @Test func damagedProjectIsListedAndCanBeDeleted() async throws {
        let store = tempStore()
        let m = AppModel.offline(projectStore: store)
        try await m.saveProject(name: "Broken", asNew: true)
        let id = try #require(m.currentProject?.id)
        let folder = id
        try Data("{ not json".utf8).write(to: folder.appendingPathComponent("project.json"))

        m.refreshProjects()
        let listed = try #require(m.projects.first)
        #expect(m.projects.count == 1)
        #expect(listed.id == id)
        #expect(listed.name == ProjectStore.unreadableName)
        #expect(listed.size > 0)
        await #expect(throws: ProjectError.self) { try await m.loadProject(listed) }

        try m.deleteProject(listed)
        #expect(m.projects.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func projectFromANewerVersionIsNotLoaded() async throws {
        let store = tempStore()
        let m = AppModel.offline(projectStore: store)
        m.set(SC_P_LEVEL, 0.2, track: 0)
        try await m.saveProject(name: "Future", asNew: true)
        let id = try #require(m.currentProject?.id)
        let file = id.appendingPathComponent("project.json")
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        json["version"] = ProjectData.currentVersion + 1
        try JSONSerialization.data(withJSONObject: json).write(to: file)

        m.set(SC_P_LEVEL, 0.9, track: 0)
        let listed = try #require(store.list().first)
        #expect(listed.name == "Future")
        await #expect(throws: ProjectError.newerVersion) { try await m.loadProject(listed) }
        #expect(approxEqual(m.value(SC_P_LEVEL, track: 0), 0.9)) // nothing was applied
    }

    @Test func listingClearsAwayAnAbandonedSave() throws {
        let store = tempStore()
        let fm = FileManager.default
        let old = store.directory.appendingPathComponent(".saving-\(UUID().uuidString)", isDirectory: true)
        let fresh = store.directory.appendingPathComponent(".saving-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        try fm.createDirectory(at: fresh, withIntermediateDirectories: true)
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-7200)], ofItemAtPath: old.path)

        #expect(store.list().isEmpty)
        #expect(!fm.fileExists(atPath: old.path))
        #expect(fm.fileExists(atPath: fresh.path)) // may be a save still being written
    }

    @Test func savingOnlyOverwritesTheLoadedProject() async throws {
        let m = AppModel.offline(projectStore: tempStore())
        m.recordSine(track: 0)
        try await m.saveProject(name: "A", asNew: true)
        let a = try #require(m.currentProject)
        try await m.saveProject(name: "B", asNew: true)
        let b = try #require(m.currentProject)
        m.set(SC_P_LEVEL, 0.2, track: 0)
        try await m.saveProject()
        #expect(m.projects.count == 2)
        #expect(m.currentProject?.id == b.id)

        m.set(SC_P_LEVEL, 1, track: 0)
        try await m.loadProject(try #require(m.projects.first { $0.id == a.id }))
        settleLoad(m)
        #expect(!approxEqual(m.value(SC_P_LEVEL, track: 0), 0.2))
        try await m.loadProject(try #require(m.projects.first { $0.id == b.id }))
        settleLoad(m)
        #expect(approxEqual(m.value(SC_P_LEVEL, track: 0), 0.2))
    }

    @Test func listedProjectsReportTheirStorageSize() async throws {
        let m = AppModel.offline(projectStore: tempStore())
        try await m.saveProject(name: "Empty", asNew: true)
        m.recordSine(track: 0)
        try await m.saveProject(name: "Full", asNew: true)
        let empty = try #require(m.projects.first { $0.name == "Empty" })
        let full = try #require(m.projects.first { $0.name == "Full" })
        #expect(empty.size > 0)
        #expect(full.size > empty.size)
        #expect(m.projectsTotalSize == empty.size + full.size)
    }

    @Test func deleteRemovesProjectAndForgetsCurrent() async throws {
        let store = tempStore()
        let m = AppModel.offline(projectStore: store)
        m.recordSine(track: 0)
        try await m.saveProject(name: "Gone", asNew: true)
        let p = try #require(m.currentProject)
        try m.deleteProject(p)
        #expect(m.projects.isEmpty)
        #expect(m.currentProject == nil)
        #expect(store.list().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: p.id.path))
    }

    @Test func newProjectClearsTracksAndResetsSettings() async throws {
        let m = AppModel.offline(projectStore: tempStore())
        m.recordSine(track: 0)
        m.recordSine(track: 2)
        m.set(SC_P_LEVEL, 0.3, track: 0)
        m.set(SC_P_SPEED, 0.5, track: 1)
        m.set(sc_mod_param(0, SC_MOD_DEST), 3, track: 1)
        m.set(SC_P_FX_ORDER, 123, track: 2)
        m.set(SC_G_MASTER, 0.2)
        try await m.saveProject(name: "Kept", asNew: true)
        m.selectedTrack = 2
        m.nav.modSlot = 3
        m.fxSlot = SC_FX_CHORUS
        m.nav.mixTab = .reverb
        m.nav.tapPage(.mod)
        #expect(m.nav.trayOpen)

        m.newProject()
        // Back to the main view.
        #expect(!m.nav.trayOpen)
        #expect(m.selectedTrack == 0)
        #expect(m.nav.page == .tape)
        #expect(m.nav.modSlot == 0)
        #expect(m.fxSlot == m.fxOrder.first)
        #expect(m.nav.mixTab == .mixer)
        m.settle()
        #expect(m.currentProject == nil)
        #expect(m.projectName == nil)
        #expect(m.projects.map(\.name) == ["Kept"]) // the saved project is untouched
        for t in 0..<CoreEngine.trackCount {
            #expect(m.status(t) == SC_TRACK_EMPTY)
            for i in 0..<CoreEngine.paramCount {
                let p = SCParamID(rawValue: UInt32(i))
                #expect(m.value(p, track: t) == m.spec(p).defaultValue, "\(m.spec(p).name) on track \(t + 1)")
            }
        }
    }

    /// Free-running LFOs keep their phase across a new project unless it restarts them: then every LFO of every
    /// track starts its cycle together.
    @Test func newProjectRestartsTheLfosTogether() {
        let m = AppModel.offline(projectStore: tempStore())
        func freeSine(_ slot: Int32, track: Int) {
            m.set(sc_mod_param(slot, SC_MOD_SYNC), 0, track: track)
            m.set(sc_mod_param(slot, SC_MOD_RATE), 0.5, track: track)
        }
        freeSine(0, track: 0)
        m.render(seconds: 0.37)
        m.newProject()
        freeSine(0, track: 0)
        freeSine(2, track: 1)
        m.render(seconds: 0.2)
        let a = m.states[0].modValues.0, b = m.states[1].modValues.2
        #expect(a != 0)
        #expect(abs(a - b) < 1e-4)
    }

    @Test func reopensTheLastOpenProjectOnLaunch() async throws {
        let store = tempStore()
        let a = AppModel.offline(projectStore: store)
        a.recordSine(track: 1)
        a.set(SC_P_LEVEL, 0.4, track: 1)
        try await a.saveProject(name: "First", asNew: true)
        try await a.saveProject(name: "Second", asNew: true)
        let first = try #require(a.projects.first { $0.name == "First" })
        try await a.loadProject(first)
        settleLoad(a)
        let tape = try #require(a.core.copySample(track: 1))

        let b = AppModel.offline(projectStore: store)
        #expect(b.currentProject == nil)
        await b.reopenLastProject()
        settleLoad(b)
        #expect(b.currentProject?.id == first.id)
        #expect(sameTape(b.core.copySample(track: 1), tape))
        #expect(approxEqual(b.value(SC_P_LEVEL, track: 1), 0.4))
    }

    @Test func newOrDeletedProjectIsNotReopened() async throws {
        let store = tempStore()
        let a = AppModel.offline(projectStore: store)
        try await a.saveProject(name: "A", asNew: true)
        a.newProject()
        // The audio is running before the load, so the calipers are current when the tape lands.
        let b = AppModel.offline(projectStore: store)
        b.settle()
        await b.reopenLastProject()
        #expect(b.currentProject == nil)

        try await b.loadProject(try #require(b.projects.first))
        #expect(store.lastOpened?.lastPathComponent == b.currentProject?.id.lastPathComponent)
        try b.deleteProject(try #require(b.currentProject))
        #expect(store.lastOpened == nil)
        let c = AppModel.offline(projectStore: store)
        await c.reopenLastProject()
        #expect(c.currentProject == nil)
    }

    @Test func missingParamsLoadAtDefaults() async throws {
        let store = tempStore()
        let m = AppModel.offline(projectStore: store)
        var data = Self.older(m.snapshot(name: "Old"))
        data.tracks[0].params.removeValue(forKey: m.spec(SC_P_LEVEL).name)
        data.globals.removeValue(forKey: m.spec(SC_G_MASTER).name)
        let id = store.newLocation(named: data.name)
        try store.save(data, samples: [nil, nil, nil, nil], sampleRate: m.core.sampleRate, to: id)
        m.set(SC_P_LEVEL, 0.1, track: 0)
        m.set(SC_G_MASTER, 0.1)
        try await m.loadProject(ProjectInfo(id: id, name: "Old", modified: data.modified))
        #expect(m.value(SC_P_LEVEL, track: 0) == m.spec(SC_P_LEVEL).defaultValue)
        #expect(m.value(SC_G_MASTER) == m.spec(SC_G_MASTER).defaultValue)
    }

    /// A project saved before the compressor (a six-effect chain) loads its chain with the compressor at the end (and
    /// the distortion, added later still, before the filter).
    @Test func olderChainGetsTheCompressorLast() async throws {
        let store = tempStore()
        let m = AppModel.offline(projectStore: store)
        var data = Self.older(m.snapshot(name: "Old"))
        data.tracks[0].fxOrder = [SC_FX_FILTER, SC_FX_CHORUS, SC_FX_PITCH, SC_FX_CRUSH, SC_FX_PHASER, SC_FX_RING]
            .map { Int($0.rawValue) }
        let id = store.newLocation(named: data.name)
        try store.save(data, samples: [nil, nil, nil, nil], sampleRate: m.core.sampleRate, to: id)
        try await m.loadProject(ProjectInfo(id: id, name: "Old", modified: data.modified))
        m.selectedTrack = 0
        #expect(m.fxOrder == [SC_FX_DIST, SC_FX_FILTER, SC_FX_CHORUS, SC_FX_PITCH, SC_FX_CRUSH, SC_FX_PHASER, SC_FX_RING,
                              SC_FX_COMP])
    }

    /// Choices and the chain load by name: a project survives their options being reordered in a later build.
    @Test func choicesAndChainLoadByName() async throws {
        let store = tempStore()
        let m = AppModel.offline(projectStore: store)
        m.set(SC_P_MODE, Float(SC_MODE_GRAIN.rawValue), track: 1)
        m.set(SC_G_METER, 2)
        var data = m.snapshot(name: "Labels")
        let mode = m.spec(SC_P_MODE), meter = m.spec(SC_G_METER)
        #expect(data.tracks[1].choices?[mode.name] == mode.choiceLabel(Int(SC_MODE_GRAIN.rawValue)))
        #expect(data.globalChoices?[meter.name] == meter.choiceLabel(2))
        #expect(data.tracks[0].fxChain == ["crush", "ring", "pitch", "phaser", "chorus", "dist", "filter", "comp"])
        // As if the options had moved since: the numbers now point elsewhere, the labels still say what was meant.
        data.tracks[1].params[mode.name] = Float(SC_MODE_LOOP.rawValue)
        data.globals[meter.name] = 0
        // A chain naming an effect this build doesn't have, and missing two it does.
        data.tracks[2].fxChain = ["comp", "flanger", "filter", "crush", "ring", "pitch"]
        data.tracks[2].fxOrder = [] // ignored when the chain is there
        let id = store.newLocation(named: data.name)
        try store.save(data, samples: [nil, nil, nil, nil], sampleRate: m.core.sampleRate, to: id)
        m.set(SC_P_MODE, Float(SC_MODE_CHOP.rawValue), track: 1)
        try await m.loadProject(ProjectInfo(id: id, name: "Labels", modified: data.modified))
        #expect(m.value(SC_P_MODE, track: 1) == Float(SC_MODE_GRAIN.rawValue))
        #expect(m.value(SC_G_METER) == 2)
        m.selectedTrack = 2
        #expect(m.fxOrder == [SC_FX_COMP, SC_FX_DIST, SC_FX_FILTER, SC_FX_CRUSH, SC_FX_RING, SC_FX_PITCH, SC_FX_PHASER,
                              SC_FX_CHORUS])
    }

    @Test func renamedParamsLoadFromTheirFormerName() async throws {
        let store = tempStore()
        let m = AppModel.offline(projectStore: store)
        var data = Self.older(m.snapshot(name: "Old"))
        data.tracks[0].params.removeValue(forKey: m.spec(SC_P_ORDER).name)
        data.tracks[0].params["Order"] = 2
        data.tracks[0].params.removeValue(forKey: m.spec(SC_P_GRAIN_SPREAD).name)
        data.tracks[0].params["Spread"] = 0.9
        data.tracks[0].params.removeValue(forKey: m.spec(SC_P_BRAKE).name)
        data.tracks[0].params["Brake"] = 1.5
        data.tracks[0].modDestinations[1] = "Spread"
        data.tracks[0].params[m.spec(sc_mod_param(1, SC_MOD_ON)).name] = 1
        data.tracks[0].params.removeValue(forKey: m.spec(SC_P_FILTER_SIZE).name)
        data.tracks[0].params["Vowel Size"] = -0.4
        data.globals.removeValue(forKey: m.spec(SC_G_DELAY_WIDTH).name)
        data.globals["Delay Width"] = 0.3
        let id = store.newLocation(named: data.name)
        try store.save(data, samples: [nil, nil, nil, nil], sampleRate: m.core.sampleRate, to: id)
        try await m.loadProject(ProjectInfo(id: id, name: "Old", modified: data.modified))
        #expect(m.value(SC_P_ORDER, track: 0) == Float(SC_ORDER_RANDOM.rawValue))
        #expect(m.value(SC_P_GRAIN_SPREAD, track: 0) == 0.9)
        #expect(m.value(SC_P_BRAKE, track: 0) == 1.5)
        #expect(m.value(SC_P_FILTER_SIZE, track: 0) == -0.4)
        #expect(m.value(SC_G_DELAY_WIDTH) == 0.3)
        // An LFO aimed at the old name keeps its destination and stays on.
        let dest = m.value(sc_mod_param(1, SC_MOD_DEST), track: 0)
        #expect(sc_mod_dest_param(Int32(dest)) == SC_P_GRAIN_SPREAD)
        #expect(m.value(sc_mod_param(1, SC_MOD_ON), track: 0) == 1)
    }

    /// A project saved before the distortion insert, as that build saved it: no distortion params, the mixer's DRIVE
    /// ("Drive") on each track, and a seven-effect chain.
    private static func beforeDistortion(_ data: ProjectData, _ m: AppModel) -> ProjectData {
        var d = older(data)
        let dist = [SC_P_DIST_ON, SC_P_DIST_TYPE, SC_P_DIST_DRIVE, SC_P_DIST_BIAS, SC_P_DIST_MIX].map { m.spec($0).name }
        for t in d.tracks.indices {
            for name in dist { d.tracks[t].params.removeValue(forKey: name) }
            d.tracks[t].params["Drive"] = 0
            d.tracks[t].fxOrder = [SC_FX_CRUSH, SC_FX_RING, SC_FX_PITCH, SC_FX_PHASER, SC_FX_CHORUS, SC_FX_FILTER, SC_FX_COMP]
                .map { Int($0.rawValue) }
        }
        return d
    }

    /// The mixer's former DRIVE loads as the distortion insert: on, SOFT at the same DRIVE, fully wet, after the whole
    /// chain (where the drive was); an LFO on it moves to the insert's DRIVE. A track whose drive was off keeps the
    /// distortion off, in its default place before the filter.
    @Test func formerMixerDriveLoadsAsTheDistortion() async throws {
        let store = tempStore()
        let m = AppModel.offline(projectStore: store)
        var data = Self.beforeDistortion(m.snapshot(name: "Old"), m)
        data.tracks[0].params["Drive"] = 0.4
        data.tracks[1].modDestinations[2] = "Drive" // drive at 0, but an LFO on it
        data.tracks[1].params[m.spec(sc_mod_param(2, SC_MOD_ON)).name] = 1
        data.tracks[1].params[m.spec(sc_mod_param(2, SC_MOD_DEPTH)).name] = 0.5
        let id = store.newLocation(named: data.name)
        try store.save(data, samples: [nil, nil, nil, nil], sampleRate: m.core.sampleRate, to: id)
        m.set(SC_P_DIST_ON, 1, track: 2) // the load must switch this off again
        try await m.loadProject(ProjectInfo(id: id, name: "Old", modified: data.modified))

        #expect(m.value(SC_P_DIST_ON, track: 0) == 1)
        #expect(m.value(SC_P_DIST_TYPE, track: 0) == Float(SC_DIST_SOFT.rawValue))
        #expect(approxEqual(m.value(SC_P_DIST_DRIVE, track: 0), 0.4))
        #expect(m.value(SC_P_DIST_BIAS, track: 0) == 0)
        #expect(m.value(SC_P_DIST_MIX, track: 0) == 1)
        m.selectedTrack = 0
        #expect(m.fxOrder.last == SC_FX_DIST)

        #expect(m.value(SC_P_DIST_ON, track: 1) == 1)
        let dest = m.value(sc_mod_param(2, SC_MOD_DEST), track: 1)
        #expect(sc_mod_dest_param(Int32(dest)) == SC_P_DIST_DRIVE)
        #expect(m.value(sc_mod_param(2, SC_MOD_ON), track: 1) == 1)

        #expect(m.value(SC_P_DIST_ON, track: 2) == 0)
        #expect(m.value(SC_P_DIST_DRIVE, track: 2) == m.spec(SC_P_DIST_DRIVE).defaultValue)
        m.selectedTrack = 2
        #expect(m.fxOrder == [SC_FX_CRUSH, SC_FX_RING, SC_FX_PITCH, SC_FX_PHASER, SC_FX_CHORUS, SC_FX_DIST, SC_FX_FILTER,
                              SC_FX_COMP])
    }

    /// BARS and SYNC were global: a project saved then gives every track the old setting.
    @Test func formerGlobalsLoadOnEveryTrack() async throws {
        let store = tempStore()
        let m = AppModel.offline(projectStore: store)
        var data = Self.older(m.snapshot(name: "Old"))
        let bars = m.spec(SC_P_REC_BARS).name, sync = m.spec(SC_P_LAUNCH).name
        for t in data.tracks.indices {
            data.tracks[t].params.removeValue(forKey: bars)
            data.tracks[t].params.removeValue(forKey: sync)
        }
        data.globals[bars] = 5
        data.globals[sync] = 1 // Beat: not the default
        let id = store.newLocation(named: data.name)
        try store.save(data, samples: [nil, nil, nil, nil], sampleRate: m.core.sampleRate, to: id)
        try await m.loadProject(ProjectInfo(id: id, name: "Old", modified: data.modified))
        for t in 0..<CoreEngine.trackCount {
            #expect(m.value(SC_P_REC_BARS, track: t) == 5)
            #expect(m.value(SC_P_LAUNCH, track: t) == Float(SC_LAUNCH_BEAT.rawValue))
        }
    }

    @Test func unsavedChangesFollowEditsSavesLoadsAndNew() async throws {
        let store = tempStore()
        let m = AppModel.offline(projectStore: store)
        #expect(!m.hasUnsavedChanges) // fresh, untouched
        m.set(SC_P_LEVEL, 0.3, track: 1)
        #expect(m.hasUnsavedChanges)
        m.set(SC_P_LEVEL, m.spec(SC_P_LEVEL).defaultValue, track: 1)
        #expect(!m.hasUnsavedChanges) // back where it started
        m.recordSine(track: 0)
        #expect(m.hasUnsavedChanges)

        try await m.saveProject(name: "A", asNew: true)
        #expect(!m.hasUnsavedChanges)
        m.render(seconds: 0.2) // playing the tape is no change
        #expect(!m.hasUnsavedChanges)
        m.set(SC_G_MASTER, 0.2)
        #expect(m.hasUnsavedChanges)

        m.newProject()
        m.settle() // the core clears the tapes at its next render
        #expect(!m.hasUnsavedChanges)
        m.freeRecording() // New Project puts the defaults back
        m.recordSine(track: 2)
        #expect(m.hasUnsavedChanges)

        try await m.loadProject(m.projects[0])
        m.settle() // track 2's tape is cleared; track 0's may still be on its way to the core
        #expect(!m.hasUnsavedChanges)
        settleLoad(m)
        #expect(!m.hasUnsavedChanges)
        m.command(SC_CMD_CLEAR, track: 0)
        m.settle()
        #expect(m.hasUnsavedChanges)
    }

    @Test func resamplingKeepsDuration() {
        let clip = SampleClip(left: (0..<44_100).map { Float($0) }, right: [Float](repeating: 1, count: 44_100))
        let out = clip.resampled(from: 44_100, to: 48_000)
        #expect(out.left.count == 48_000)
        #expect(out.right.count == 48_000)
        #expect(out.left.first == 0)
        #expect(abs(out.left[24_000] - 22_050) < 1)
    }
}
