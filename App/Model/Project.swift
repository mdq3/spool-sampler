import AVFoundation
import PlatformUI
import Foundation
import SamplerCore

/// A saved project as listed: its file (a `.spool` package, which is also its identity), name, when it was last saved
/// and the storage it takes up (0 when not measured).
struct ProjectInfo: Identifiable, Hashable, Sendable {
    /// The project's package.
    let id: URL
    let name: String
    let modified: Date
    var size: Int64 = 0
    /// False for a project in iCloud not yet on this device (it is downloaded when opened).
    var isDownloaded = true

    /// `id` is kept in one form (symlinks resolved, as a folder), so the same package listed, saved or remembered
    /// compares equal however its URL was made.
    init(id: URL, name: String, modified: Date, size: Int64 = 0, isDownloaded: Bool = true) {
        self.id = URL(fileURLWithPath: id.resolvingSymlinksInPath().standardizedFileURL.path, isDirectory: true)
        self.name = name
        self.modified = modified
        self.size = size
        self.isDownloaded = isDownloaded
    }
}

/// Everything a project holds except the audio: every parameter of every track and the globals.
/// Params are stored by name (not by enum index), so projects survive params being added or
/// reordered in the core; a param missing from the file loads at its default. Choices, and the insert chain, are
/// stored by name too (beside their numbers, which older builds read), so they survive their options being reordered.
struct ProjectData: Codable, Sendable, Equatable {
    static let currentVersion = 1

    struct Track: Codable, Sendable, Equatable {
        /// Plain-unit values by param name (all track params except the FX order and LFO destinations).
        var params: [String: Float]
        /// Each LFO slot's destination, by the destination param's name ("" in older projects: none, loads as the
        /// first destination with the LFO switched off).
        var modDestinations: [String]
        /// The insert chain as SCInsert raw values, first effect first (read only when `fxChain` is missing).
        var fxOrder: [Int]
        /// The insert chain by `SCInsert.key`, first effect first (missing in older projects).
        var fxChain: [String]? = nil
        /// Choice params by label, by param name (missing in older projects; `params` has them as numbers).
        var choices: [String: String]? = nil
        /// Whether a sample file was saved for this track.
        var hasSample: Bool
        /// The sample's tempo grid, if it has one (missing in older projects).
        var take: TakeGrid?
        /// What the saved tape is multiplied by on loading (missing: 1). A tape louder than full scale is saved scaled
        /// down to fit the file's 24-bit whole numbers (Apple Lossless) and scaled back up on loading.
        var tapeScale: Float? = nil
    }

    var version = Self.currentVersion
    var name: String
    var modified: Date
    var tracks: [Track]
    /// Global params by name.
    var globals: [String: Float]
    /// Global choices by label, by param name (missing in older projects).
    var globalChoices: [String: String]? = nil
}

/// Projects on disk: one `.spool` package per project (a folder Finder and Files show as one file), named as the
/// project is, holding `project.json` and a `trackN.caf` (32-bit float, stereo) for each track that has a sample. The
/// file is the project: its name is the project's (a project renamed in Finder is renamed), and it is known by its
/// location. Projects saved before were folders named by a UUID: `list` moves them into packages once.
struct ProjectStore: Sendable {
    /// Where the projects are: iCloud Drive's Spool folder (`ProjectStore.iCloud`), else the device's own.
    let directory: URL
    /// This device's own notes (the project open last, recent projects): bookmarks, which mean nothing on another device,
    /// so never in iCloud.
    let stateDirectory: URL
    /// True when `directory` is in iCloud.
    let isInICloud: Bool

    init(directory: URL, stateDirectory: URL? = nil, isInICloud: Bool = false) {
        self.directory = directory
        self.stateDirectory = stateDirectory ?? directory
        self.isInICloud = isInICloud
    }

    /// The project file type (declared in each app's Info.plist, `project.yml`).
    static let typeIdentifier = "com.mdq3.spool.project"
    static let fileExtension = "spool"
    /// A project as one file, to send (mail, messages, anything): its package zipped (`ZipArchive`), opened by Spool
    /// on any device. Unzips as any zip (renamed `.zip`) to the `.spool`.
    static let archiveTypeIdentifier = "com.mdq3.spool.archive"
    static let archiveExtension = "spoolz"

    /// The project at `url` as a `.spoolz`, made in a folder of its own in the temporary folder (the caller's to clear).
    static func makeArchive(of url: URL) throws -> URL {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let archive = FileManager.default.temporaryDirectory
            .appendingPathComponent("share-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(name(of: url)).appendingPathExtension(archiveExtension)
        try ZipArchive.zip(folder: url, to: archive)
        return archive
    }

    /// The `.spool` in a `.spoolz`, unpacked in a folder of its own in the temporary folder.
    static func unpackArchive(_ url: URL) throws -> URL {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("unpack-\(UUID().uuidString)", isDirectory: true)
        let tops = try ZipArchive.unzip(url, into: folder)
        guard let project = tops.first(where: { $0.pathExtension == fileExtension }) else { throw ZipArchive.Failure.notAZip }
        // Named as the archive is (it may have been renamed after it was made).
        let named = folder.appendingPathComponent(name(of: url)).appendingPathExtension(fileExtension)
        if named.lastPathComponent != project.lastPathComponent { try FileManager.default.moveItem(at: project, to: named) }
        return named
    }

    static var standard: ProjectStore {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return ProjectStore(directory: docs.appendingPathComponent("Projects", isDirectory: true))
    }

    private static let dataFile = "project.json"
    private static func sampleFile(_ track: Int) -> String { "track\(track + 1).caf" }

    /// The project's name: its file's, without the extension.
    static func name(of url: URL) -> String { url.deletingPathExtension().lastPathComponent }

    /// Where a new project called `name` goes: its name made fit for a file name, and numbered ("Jam 2") if a project
    /// of that name is there already.
    func newLocation(named name: String) -> URL {
        let base = Self.fileName(name)
        let fm = FileManager.default
        var n = 1
        while true {
            let candidate = directory.appendingPathComponent(n == 1 ? base : "\(base) \(n)", isDirectory: true)
                .appendingPathExtension(Self.fileExtension)
            if !fm.fileExists(atPath: candidate.path), !fm.fileExists(atPath: Self.placeholder(for: candidate).path) {
                return candidate
            }
            n += 1
        }
    }

    /// A project name as a file name: no path separators or colons (Finder's way of showing "/"), no leading dot
    /// (a hidden file), not empty, not overlong.
    static func fileName(_ name: String) -> String {
        var s = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix(".") { s.removeFirst() }
        s = String(s.prefix(100)).trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? "Untitled" : s
    }

    /// Name listed for a project folder whose data can't be read (damaged): still listed, so it can be deleted;
    /// opening it says why it can't be. (One saved by a newer version of the app is listed by its name.)
    static let unreadableName = "Unreadable project"

    /// Saved projects, most recently saved first. Also clears away what a save cut short (by the app being closed
    /// during it) left behind.
    func list() -> [ProjectInfo] {
        moveOldProjectsIn()
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .ubiquitousItemDownloadingStatusKey]
        guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else {
            return []
        }
        return items.compactMap { url -> ProjectInfo? in
            let values = try? url.resourceValues(forKeys: keys)
            let modified = values?.contentModificationDate ?? .distantPast
            if let project = Self.project(ofPlaceholder: url) { // iOS: in iCloud, not on this device yet
                return ProjectInfo(id: project, name: Self.name(of: project), modified: modified, isDownloaded: false)
            }
            if let status = values?.ubiquitousItemDownloadingStatus, status == .notDownloaded {
                // The Mac: listed by its file alone, as reading it would wait for its download.
                return ProjectInfo(id: url, name: Self.name(of: url), modified: modified, isDownloaded: false)
            }
            if url.lastPathComponent.hasPrefix(Self.stagingPrefix) {
                // An hour old: no save takes that long, so it isn't one still being written.
                if modified < Date().addingTimeInterval(-3600) { try? fm.removeItem(at: url) }
                return nil
            }
            guard url.pathExtension == Self.fileExtension else { return nil }
            let size = Self.storageSize(of: url)
            guard let json = try? Data(contentsOf: url.appendingPathComponent(Self.dataFile)),
                  let data = try? Self.decoder.decode(ProjectData.self, from: json) else {
                return ProjectInfo(id: url, name: Self.unreadableName, modified: modified, size: size)
            }
            return ProjectInfo(id: url, name: Self.name(of: url), modified: data.modified, size: size)
        }
        .sorted { $0.modified > $1.modified }
    }

    private static let stagingPrefix = ".saving-"

    /// Projects saved before packages (a folder named by a UUID, the name inside) become `Name.spool`; the project
    /// that was open last is still the one reopened.
    private func moveOldProjectsIn() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        let last = (try? Data(contentsOf: lastOpenFile)).flatMap(legacyLastOpened)
        for old in items where UUID(uuidString: old.lastPathComponent) != nil {
            let name = (try? Data(contentsOf: old.appendingPathComponent(Self.dataFile)))
                .flatMap { try? Self.decoder.decode(ProjectData.self, from: $0) }?.name ?? "Untitled"
            let new = newLocation(named: name)
            guard (try? fm.moveItem(at: old, to: new)) != nil else { continue }
            if last == old.lastPathComponent { setLastOpened(new) }
        }
    }

    /// The project's data alone (no samples), checking it can be read.
    func peek(_ url: URL) throws -> ProjectData {
        try Self.decode(Data(contentsOf: url.appendingPathComponent(Self.dataFile)))
    }

    /// The project data in `json`; throws for data from a newer version of the app (which this one would misread).
    private static func decode(_ json: Data) throws -> ProjectData {
        let data: ProjectData
        do {
            data = try decoder.decode(ProjectData.self, from: json)
        } catch {
            throw ProjectError.unreadable
        }
        guard data.version <= ProjectData.currentVersion else { throw ProjectError.newerVersion }
        return data
    }

    /// Bytes the files in a folder take up on disk (their allocated size, else their length).
    static func storageSize(of folder: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in files {
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            total += Int64(v.totalFileAllocatedSize ?? v.fileSize ?? 0)
        }
        return total
    }

    /// Writes the project to `url` (replacing what is there: the same project saved again). `samples` has one entry per
    /// track, nil for an empty one. The new copy is written apart and swapped in only when complete: in the system's
    /// item-replacement folder for `url`'s volume (where a sandboxed app may write beside any file it may save),
    /// else beside it.
    func save(_ data: ProjectData, samples: [SampleClip?], sampleRate: Double, to url: URL) throws {
        var data = data
        let fm = FileManager.default
        let parent = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: parent.path) { try fm.createDirectory(at: parent, withIntermediateDirectories: true) }
        let scratch = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { if let scratch { try? fm.removeItem(at: scratch) } }
        let staging = scratch?.appendingPathComponent(url.lastPathComponent, isDirectory: true)
            ?? parent.appendingPathComponent(Self.stagingPrefix + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            for (t, clip) in samples.enumerated() {
                guard let clip, !clip.left.isEmpty else { continue }
                let scale = try Self.write(clip, sampleRate: sampleRate,
                                           to: staging.appendingPathComponent(Self.sampleFile(t)))
                if t < data.tracks.count { data.tracks[t].tapeScale = scale == 1 ? nil : scale }
            }
            try Self.encoder.encode(data).write(to: staging.appendingPathComponent(Self.dataFile), options: .atomic)
            try Self.coordinated(writing: url, options: .forReplacing) { dest in
                if fm.fileExists(atPath: dest.path) {
                    _ = try fm.replaceItemAt(dest, withItemAt: staging)
                } else {
                    try fm.moveItem(at: staging, to: dest)
                }
            }
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    /// The project's data and its samples, each with the sample rate it was saved at.
    func load(_ url: URL) throws -> (ProjectData, [(clip: SampleClip, sampleRate: Double)?]) {
        try Self.coordinated(reading: url) { try loadFiles($0) }
    }

    private func loadFiles(_ dir: URL) throws -> (ProjectData, [(clip: SampleClip, sampleRate: Double)?]) {
        let data = try Self.decode(Data(contentsOf: dir.appendingPathComponent(Self.dataFile)))
        let samples = try data.tracks.indices.map { t -> (clip: SampleClip, sampleRate: Double)? in
            guard data.tracks[t].hasSample else { return nil }
            return try Self.read(dir.appendingPathComponent(Self.sampleFile(t)), scale: data.tracks[t].tapeScale ?? 1)
        }
        return (data, samples)
    }

    func delete(_ url: URL) throws {
        try Self.coordinated(writing: url, options: .forDeleting) { try FileManager.default.removeItem(at: $0) }
    }

    private var lastOpenFile: URL { stateDirectory.appendingPathComponent(".last-open") }
    private var recentFile: URL { stateDirectory.appendingPathComponent(".recent") }

    /// The project that was open when the app last ran (nil for none, or unsaved work), wherever it was saved: kept as
    /// a bookmark (`FileAccess`), so it is found after being moved, and a sandboxed Mac app may open it again.
    var lastOpened: URL? {
        moveOldProjectsIn()
        guard let data = try? Data(contentsOf: lastOpenFile), legacyLastOpened(data) == nil else { return nil }
        return FileAccess.resolve(data)
    }

    /// What older builds kept in `.last-open`: the open project's folder name (a UUID), as text.
    private func legacyLastOpened(_ data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              UUID(uuidString: text) != nil else { return nil }
        return text
    }

    func setLastOpened(_ url: URL?) {
        let fm = FileManager.default
        if let url, let bookmark = FileAccess.bookmark(url) {
            try? fm.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
            try? bookmark.write(to: lastOpenFile, options: .atomic)
        } else {
            try? fm.removeItem(at: lastOpenFile)
        }
    }

    /// Projects opened or saved lately, the latest first (File > Open Recent on the Mac): the ones still there.
    var recent: [URL] {
        recentBookmarks.compactMap(FileAccess.resolve).filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private var recentBookmarks: [Data] {
        (try? Data(contentsOf: recentFile)).flatMap { try? PropertyListDecoder().decode([Data].self, from: $0) } ?? []
    }

    static let recentLimit = 10

    /// Puts `url` first in the recent projects (once).
    func noteRecent(_ url: URL) {
        guard let bookmark = FileAccess.bookmark(url) else { return }
        let path = url.standardizedFileURL.path
        let others = recentBookmarks.filter { FileAccess.resolve($0)?.standardizedFileURL.path != path }
        writeRecent([bookmark] + others.prefix(Self.recentLimit - 1))
    }

    func clearRecent() { writeRecent([]) }

    private func writeRecent(_ bookmarks: [Data]) {
        try? FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        if let data = try? PropertyListEncoder().encode(bookmarks) { try? data.write(to: recentFile, options: .atomic) }
    }

    // MARK: - Audio files

    /// Writes the tape as 24-bit Apple Lossless in a CAF file: about a third of the 32-bit float it is in memory (and
    /// was saved as before), and transparent (24 bits: 144 dB under full scale). A tape louder than full scale is
    /// scaled down to fit; returns the scale to multiply it by on loading (1: none). Older projects' float files still load.
    private static func write(_ clip: SampleClip, sampleRate: Double, to url: URL) throws -> Float {
        let n = clip.left.count
        let right = clip.right.count == n ? clip.right : clip.left
        let peak = max(clip.left.reduce(0) { max($0, abs($1)) }, right.reduce(0) { max($0, abs($1)) })
        let scale: Float = peak > fullScale ? peak / fullScale : 1
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 2, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)),
              let ch = buffer.floatChannelData else { throw ProjectError.audio }
        buffer.frameLength = AVAudioFrameCount(n)
        for (c, x) in [clip.left, right].enumerated() {
            x.withUnsafeBufferPointer { src in
                for i in 0..<n { ch[c][i] = src[i] / scale }
            }
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatAppleLossless,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitDepthHintKey: 24,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
        file.close()
        return scale
    }

    /// The loudest a saved sample is (a little under 1, so 24-bit rounding never clips).
    private static let fullScale: Float = 0.999

    private static func read(_ url: URL, scale: Float) throws -> (clip: SampleClip, sampleRate: Double) {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let n = Int(file.length)
        guard n > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else {
            throw ProjectError.audio
        }
        try file.read(into: buffer)
        guard let ch = buffer.floatChannelData else { throw ProjectError.audio }
        let got = Int(buffer.frameLength)
        var left = Array(UnsafeBufferPointer(start: ch[0], count: got))
        var right = format.channelCount > 1 ? Array(UnsafeBufferPointer(start: ch[1], count: got)) : left
        if scale != 1 {
            for i in 0..<got { left[i] *= scale; right[i] *= scale }
        }
        return (SampleClip(left: left, right: right), format.sampleRate)
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        // Fractions of a second, so two saves in the same second still list in the order they were made.
        e.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(date.formatted(Self.preciseDate))
        }
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        // Reads dates with or without fractions of a second (older saves have none).
        d.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            let text = try c.decode(String.self)
            if let date = try? Date(text, strategy: Self.preciseDate) { return date }
            if let date = try? Date(text, strategy: .iso8601) { return date }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Not an ISO 8601 date: \(text)")
        }
        return d
    }()

    private static let preciseDate = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
}

enum ProjectError: LocalizedError {
    case audio
    case unreadable
    case newerVersion

    var errorDescription: String? {
        switch self {
        case .audio: "A track's audio couldn't be read or written."
        case .unreadable: "The project's settings are damaged and can't be read."
        case .newerVersion: "The project was saved by a newer version of Spool. Update the app to open it."
        }
    }
}

extension SampleClip {
    /// The clip resampled (linear interpolation) from one sample rate to another.
    func resampled(from source: Double, to target: Double) -> SampleClip {
        guard source > 0, target > 0, abs(source - target) > 0.5, left.count > 1 else { return self }
        let n = max(1, Int((Double(left.count) * target / source).rounded()))
        let step = source / target
        func convert(_ x: [Float]) -> [Float] {
            (0..<n).map { i in
                let pos = Double(i) * step
                let j = min(Int(pos), x.count - 1), k = min(j + 1, x.count - 1)
                let f = Float(pos - Double(j))
                return x[j] + (x[k] - x[j]) * f
            }
        }
        return SampleClip(left: convert(left), right: convert(right.count == left.count ? right : left), grid: grid)
    }
}

// MARK: - Saving and loading the model's state

extension AppModel {
    /// The project name to show: the loaded or last saved project's, or nil for unsaved work.
    var projectName: String? { currentProject?.name }

    /// The name to show for the project: its own, else an untitled one's (as opened from a `.spoolz`), else "Untitled".
    var displayName: String { currentProject?.name ?? untitledName ?? "Untitled" }

    func refreshProjects() {
        projects = projectStore.list()
    }

    /// Bytes all saved projects take up on disk.
    var projectsTotalSize: Int64 { projects.reduce(0) { $0 + $1.size } }

    /// Loads the project that was open when the app last ran, if it is still there (wherever it has moved to).
    func reopenLastProject() async {
        guard currentProject == nil, reopensLastProject else { return }
        guard let url = projectStore.lastOpened, FileManager.default.fileExists(atPath: url.path) else {
            projectStore.setLastOpened(nil)
            return
        }
        do {
            try await openProject(at: url)
        } catch {
            projectStore.setLastOpened(nil)
        }
    }

    /// Loads the project saved at `url` (any `.spool` file: from the Open dialog, Open Recent, Finder).
    func openProject(at url: URL) async throws {
        try await loadProject(ProjectInfo(id: url, name: ProjectStore.name(of: url), modified: Date()))
    }

    /// A `.spool` handed to the app from outside (Files, AirDrop: iOS gets a copy in Documents/Inbox) is copied into the
    /// projects folder under a free name, and the handed copy cleared away, so it is listed with the rest. One that is
    /// in the projects folder already is left where it is.
    func importProject(from url: URL) async throws -> ProjectInfo {
        let store = projectStore
        let dest = try await Task.detached { () throws -> URL in
            let fm = FileManager.default
            if url.pathExtension == ProjectStore.archiveExtension { // a .spoolz: its .spool, brought in
                let unpacked = try ProjectStore.unpackArchive(url)
                defer { try? fm.removeItem(at: unpacked.deletingLastPathComponent()) }
                try fm.createDirectory(at: store.directory, withIntermediateDirectories: true)
                let dest = store.newLocation(named: ProjectStore.name(of: unpacked))
                try fm.moveItem(at: unpacked, to: dest)
                if url.deletingLastPathComponent().lastPathComponent == "Inbox" { try? fm.removeItem(at: url) }
                return dest
            }
            let folder = store.directory.resolvingSymlinksInPath().standardizedFileURL.path
            if url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path == folder {
                return url
            }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            try fm.createDirectory(at: store.directory, withIntermediateDirectories: true)
            let dest = store.newLocation(named: ProjectStore.name(of: url))
            try fm.copyItem(at: url, to: dest)
            if url.deletingLastPathComponent().lastPathComponent == "Inbox" { try? fm.removeItem(at: url) }
            return dest
        }.value
        _ = try projectStore.peek(dest) // not a project we can read: say so now, not on loading
        refreshProjects()
        return ProjectInfo(id: dest, name: ProjectStore.name(of: dest), modified: Date())
    }

    /// Opens a `.spool` handed to the app (iOS): brought into the projects folder, then loaded, or, with work that would
    /// be lost, offered in the projects sheet, which asks first.
    func openHandedFile(_ url: URL) async {
        do {
            let project = try await importProject(from: url)
            if hasUnsavedChanges {
                nav.projects = .open(project)
            } else {
                try await loadProject(project)
            }
        } catch {
            nav.projects = .failed(error.localizedDescription)
        }
    }

    /// Opens a `.spoolz` (the Mac) as a new, untitled project named as it is: its files go nowhere until it is saved
    /// (the Save dialog then), as a project opened from an attachment should.
    func openArchive(_ url: URL) async throws {
        let unpacked = try await Task.detached { try ProjectStore.unpackArchive(url) }.value
        defer { try? FileManager.default.removeItem(at: unpacked.deletingLastPathComponent()) }
        try await loadProject(ProjectInfo(id: unpacked, name: ProjectStore.name(of: unpacked), modified: Date()),
                              asUntitled: true)
    }

    /// Saves the current tracks and settings to `url` (the Save dialog's choice; replacing what is there), named as
    /// the file is, which becomes the open project.
    func saveProject(to url: URL) async throws {
        try await write(to: url, title: ProjectStore.name(of: url))
    }

    /// Saves the current tracks and settings over the current project when `asNew` is false and
    /// there is one, otherwise as a new project called `name`. Never over any other project.
    func saveProject(name: String? = nil, asNew: Bool = false) async throws {
        let existing = asNew ? nil : currentProject
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (trimmed?.isEmpty == false ? trimmed : nil) ?? existing?.name ?? "Untitled"
        try await write(to: existing?.id ?? projectStore.newLocation(named: title), title: title)
    }

    private func write(to url: URL, title: String) async throws {
        var snap = snapshot(name: title)
        let samples = (0..<CoreEngine.trackCount).map { t in
            snap.tracks[t].hasSample ? core.copySample(track: t) : nil
        }
        for t in snap.tracks.indices { snap.tracks[t].take = samples[t]?.grid }
        let data = snap
        let rate = core.sampleRate
        let store = projectStore
        projectBusy = true
        defer { projectBusy = false }
        try await Task.detached { try store.save(data, samples: samples, sampleRate: rate, to: url) }.value
        currentProject = ProjectInfo(id: url, name: ProjectStore.name(of: url), modified: data.modified)
        savedState = SavedState(data, samples: samples)
        refreshProjects()
    }

    /// Replaces every track's sample and every setting with the project's. Tracks arrive stopped.
    func loadProject(_ info: ProjectInfo, asUntitled: Bool = false) async throws {
        let store = projectStore
        projectBusy = true
        defer { projectBusy = false }
        let (data, samples) = try await Task.detached {
            try await ProjectStore.download(info.id)
            return try store.load(info.id)
        }.value
        let clips = samples.enumerated().map { t, sample in
            sample.map { s -> SampleClip in
                var clip = s.clip.resampled(from: s.sampleRate, to: core.sampleRate)
                clip.grid = t < data.tracks.count ? data.tracks[t].take : nil
                return clip
            }
        }
        apply(data, samples: clips)
        if asUntitled {
            currentProject = nil
            untitledName = ProjectStore.name(of: info.id)
            savedState = nil // nowhere saved: unsaved work
        } else {
            currentProject = ProjectInfo(id: info.id, name: ProjectStore.name(of: info.id), modified: data.modified)
            markSaved(samples: clips)
        }
    }

    /// Starts an empty, untitled project: every track cleared, every setting at its default, and the view back
    /// at the start (track 1, the tray closed, each page at its first tab). Nothing is written to disk until it is saved.
    func newProject() {
        apply(ProjectData(name: "Untitled", modified: Date(), tracks: [], globals: [:]), samples: [])
        currentProject = nil
        untitledName = nil
        resetView()
        markSaved(samples: [])
    }

    func deleteProject(_ info: ProjectInfo) throws {
        try projectStore.delete(info.id)
        if currentProject?.id == info.id { currentProject = nil }
        refreshProjects()
    }

    // MARK: Unsaved changes

    /// True when the tracks or settings differ from the project as last saved or loaded (or from a new, empty
    /// project). Copies every tape to compare it, so call it on a tap, not every frame.
    var hasUnsavedChanges: Bool {
        guard let savedState else { return true }
        let samples = (0..<CoreEngine.trackCount).map { t in
            pendingPastes.last(where: { $0.0 == t })?.1 ?? core.copySample(track: t)
        }
        return SavedState(snapshot(name: ""), samples: samples) != savedState
    }

    /// Takes the current settings, with `samples` as the tapes (a load's tapes may still be on their way to the
    /// core), as the saved state.
    func markSaved(samples: [SampleClip?]) {
        let tapes = (0..<CoreEngine.trackCount).map { t in t < samples.count ? samples[t] : nil }
        savedState = SavedState(snapshot(name: ""), samples: tapes)
    }

    // MARK: Snapshot

    private static var modDestParams: Set<Int> {
        Set((0..<Int(SC_NUM_MODS)).map { Int(sc_mod_param(Int32($0), SC_MOD_DEST).rawValue) })
    }

    /// Names params were saved under before a rename, so older projects still load them.
    private static let formerNames: [Int: String] = [
        Int(SC_P_ORDER.rawValue): "Order",
        Int(SC_P_GRAIN_SPREAD.rawValue): "Spread",
        Int(SC_G_DELAY_WIDTH.rawValue): "Delay Width",
        Int(SC_P_EQ_B1_SHAPE.rawValue): "EQ Band 1 Shape",
        Int(SC_P_EQ_B3_SHAPE.rawValue): "EQ Band 3 Shape",
        Int(SC_P_BRAKE.rawValue): "Brake",
        Int(SC_P_FILTER_SIZE.rawValue): "Vowel Size",
    ]

    /// Whether `name` is what param `p` is saved under now, or was before a rename.
    private static func isName(_ name: String, of p: SCParamID) -> Bool {
        ParamSpec(p).name == name || formerNames[Int(p.rawValue)] == name
    }

    /// Params saved under their name (the rest are saved in their own form).
    private static func isPlainTrackParam(_ i: Int) -> Bool {
        i != Int(SC_P_FX_ORDER.rawValue) && !modDestParams.contains(i)
    }

    func snapshot(name: String) -> ProjectData {
        let tracks = (0..<CoreEngine.trackCount).map { t -> ProjectData.Track in
            var params: [String: Float] = [:]
            for i in 0..<CoreEngine.trackParamCount where Self.isPlainTrackParam(i) {
                params[specs[i].name] = core.get(specs[i].id, track: t)
            }
            let dests = (0..<Int(SC_NUM_MODS)).map { slot -> String in
                let idx = Int32(core.get(sc_mod_param(Int32(slot), SC_MOD_DEST), track: t).rounded())
                return idx > 0 ? spec(sc_mod_dest_param(idx)).name : ""
            }
            var order = [Int32](repeating: 0, count: Int(SC_NUM_INSERTS))
            sc_fx_order_decode(Int32(core.get(SC_P_FX_ORDER, track: t)), &order)
            let status = core.state(track: t).status
            return ProjectData.Track(params: params, modDestinations: dests, fxOrder: order.map { Int($0) },
                                     fxChain: order.map { SCInsert(rawValue: UInt32($0)).key },
                                     choices: choiceLabels(params),
                                     hasSample: status != SC_TRACK_EMPTY && core.copySampleFrames(track: t) > 0)
        }
        var globals: [String: Float] = [:]
        for i in CoreEngine.trackParamCount..<CoreEngine.paramCount { globals[specs[i].name] = core.get(specs[i].id, track: 0) }
        return ProjectData(name: name, modified: Date(), tracks: tracks, globals: globals,
                           globalChoices: choiceLabels(globals))
    }

    /// The labels of the choices among `values` (by param name).
    private func choiceLabels(_ values: [String: Float]) -> [String: String] {
        var labels: [String: String] = [:]
        for s in specs where s.hasUniqueLabels {
            if let v = values[s.name], let label = s.choiceLabel(Int(v.rounded())) { labels[s.name] = label }
        }
        return labels
    }

    /// A saved value of param `s` (saved under `name`): by its label if the project has one that is still an option,
    /// else as saved.
    private static func saved(_ s: ParamSpec, named name: String, values: [String: Float],
                              labels: [String: String]?) -> Float? {
        if let label = labels?[name], let v = s.choiceValue(labelled: label) { return v }
        return values[name]
    }

    /// The saved chain: by key, else by number (older projects); options it doesn't know are left out, and inserts it
    /// doesn't hold (added since) join the end, but for the distortion: before the filter, its default place, or last
    /// where it takes over the mixer's former DRIVE (`distortionLast`), which came after the whole chain.
    private static func savedChain(_ track: ProjectData.Track?, distortionLast: Bool = false) -> [Int32] {
        guard let track else { // none saved (a new project): the default chain
            var order = [Int32](repeating: 0, count: Int(SC_NUM_INSERTS))
            sc_fx_order_decode(Int32(ParamSpec(SC_P_FX_ORDER).defaultValue), &order)
            return order
        }
        var chain: [SCInsert] = []
        if let keys = track.fxChain {
            for k in keys { if let fx = SCInsert.all.first(where: { $0.key == k }), !chain.contains(fx) { chain.append(fx) } }
        } else {
            for i in track.fxOrder where (0..<Int(SC_NUM_INSERTS)).contains(i) {
                let fx = SCInsert(rawValue: UInt32(i))
                if !chain.contains(fx) { chain.append(fx) }
            }
        }
        if !chain.contains(SC_FX_DIST) && !distortionLast, let filter = chain.firstIndex(of: SC_FX_FILTER) {
            chain.insert(SC_FX_DIST, at: filter)
        }
        for fx in SCInsert.all where !chain.contains(fx) { chain.append(fx) }
        return chain.map { Int32($0.rawValue) }
    }

    // MARK: Apply

    private func apply(_ data: ProjectData, samples: [SampleClip?]) {
        endScrub()
        pendingPastes.removeAll()
        edits.clearUndos()
        for t in 0..<CoreEngine.trackCount {
            let track = t < data.tracks.count ? data.tracks[t] : nil
            let clip = t < samples.count ? samples[t] : nil
            let status = core.state(track: t).status
            if clip == nil {
                if status != SC_TRACK_EMPTY { command(SC_CMD_CLEAR, track: t) }
            } else if status != SC_TRACK_EMPTY {
                // Ends a recording (it would keep writing to the old tape) and lines the tracks up.
                command(SC_CMD_STOP, track: t)
            }
            for i in 0..<CoreEngine.trackParamCount where Self.isPlainTrackParam(i) {
                let s = specs[i]
                let params = track?.params ?? [:], labels = track?.choices
                // A param that was once global (BARS, SYNC) takes its old global value on every track.
                let saved = Self.saved(s, named: s.name, values: params, labels: labels)
                    ?? Self.formerNames[i].flatMap { Self.saved(s, named: $0, values: params, labels: labels) }
                    ?? (track == nil ? nil : Self.saved(s, named: s.name, values: data.globals, labels: data.globalChoices))
                set(s.id, saved ?? s.defaultValue, track: t)
            }
            for slot in 0..<Int(SC_NUM_MODS) {
                let name = track.flatMap { slot < $0.modDestinations.count ? $0.modDestinations[slot] : nil } ?? ""
                set(sc_mod_param(Int32(slot), SC_MOD_DEST), Float(modDestIndex(named: name)), track: t)
            }
            if let track { applySwitchesOfOlderProject(track, track: t) }
            let driveMoved = track.map { applyDriveOfOlderProject($0, track: t) } ?? false
            // An LFO aimed at a param that no longer exists (SCAN) would land on the first destination: switch it off.
            for slot in 0..<Int(SC_NUM_MODS) {
                let name = track.flatMap { slot < $0.modDestinations.count ? $0.modDestinations[slot] : nil } ?? ""
                if !name.isEmpty && !Self.isModDest(name) { set(sc_mod_param(Int32(slot), SC_MOD_ON), 0, track: t) }
            }
            // Every LFO starts its cycle afresh, together (free-running ones would carry the old phase over).
            command(SC_CMD_RESET_LFOS, track: t)
            // Saved before the compressor or the distortion, a chain is short of them: see `savedChain`.
            set(SC_P_FX_ORDER, Float(max(0, sc_fx_order_encode(Self.savedChain(track, distortionLast: driveMoved)))),
                track: t)
            if let clip { pendingPastes.append((t, clip)) }
        }
        for i in CoreEngine.trackParamCount..<CoreEngine.paramCount {
            let s = specs[i]
            let saved = Self.saved(s, named: s.name, values: data.globals, labels: data.globalChoices)
                ?? Self.formerNames[i].flatMap { Self.saved(s, named: $0, values: data.globals, labels: data.globalChoices) }
            set(s.id, saved ?? s.defaultValue)
        }
        pumpPastes()
        refreshWaveformNow()
    }

    /// Destinations that moved to another param, by the name older projects saved them under: the mixer's DRIVE became
    /// the distortion insert's (`applyDriveOfOlderProject`).
    private static let movedDestinations: [String: SCParamID] = ["Drive": SC_P_DIST_DRIVE]

    private static func isModDest(_ name: String) -> Bool {
        movedDestinations[name] != nil
            || (1...max(1, Int(sc_mod_dest_count()))).contains { isName(name, of: sc_mod_dest_param(Int32($0))) }
    }

    /// The destination saved under `name`; the first one for none ("" in projects saved before every LFO had one).
    private func modDestIndex(named name: String) -> Int {
        let count = Int(sc_mod_dest_count())
        let moved = Self.movedDestinations[name]
        return (1...max(1, count)).first {
            let p = sc_mod_dest_param(Int32($0))
            return moved.map { p == $0 } ?? Self.isName(name, of: p)
        } ?? 1
    }

    /// Projects saved before the distortion insert had a DRIVE on each mixer strip: a tanh after the whole insert chain,
    /// what the insert's SOFT type is at the same DRIVE. One that was turned up (or modulated, its LFOs now aimed at the
    /// insert's DRIVE) loads as the distortion switched on, SOFT, fully wet, last in the chain (`savedChain`), so the
    /// project sounds as it did. Returns whether it did.
    private func applyDriveOfOlderProject(_ saved: ProjectData.Track, track t: Int) -> Bool {
        guard saved.params[spec(SC_P_DIST_ON).name] == nil else { return false }
        let drive = saved.params["Drive"] ?? 0
        let modulated = (0..<Int(SC_NUM_MODS)).contains { slot in
            slot < saved.modDestinations.count && saved.modDestinations[slot] == "Drive"
                && value(sc_mod_param(Int32(slot), SC_MOD_ON), track: t) > 0.5
        }
        guard drive > 0.001 || modulated else { return false }
        set(SC_P_DIST_ON, 1, track: t)
        set(SC_P_DIST_TYPE, Float(SC_DIST_SOFT.rawValue), track: t)
        set(SC_P_DIST_DRIVE, drive, track: t)
        set(SC_P_DIST_BIAS, 0, track: t)
        set(SC_P_DIST_MIX, 1, track: t)
        return true
    }

    /// Projects saved before effects and LFOs had ON switches turned an effect on with its MIX and an LFO with its
    /// DEPTH and destination. A switch missing from the file is set so the project sounds as it did: on where the
    /// amount was above 0 (and the LFO had a destination). The saved MIX / DEPTH are kept either way.
    private func applySwitchesOfOlderProject(_ saved: ProjectData.Track, track t: Int) {
        func savedValue(_ p: SCParamID) -> Float? { saved.params[spec(p).name] }
        for fx in SCInsert.all where savedValue(fx.onParam) == nil {
            set(fx.onParam, (savedValue(fx.mixParam) ?? 0) > 0 ? 1 : 0, track: t)
        }
        for slot in 0..<Int(SC_NUM_MODS) {
            let on = sc_mod_param(Int32(slot), SC_MOD_ON)
            guard savedValue(on) == nil else { continue }
            let hasDest = slot < saved.modDestinations.count && !saved.modDestinations[slot].isEmpty
            let depth = savedValue(sc_mod_param(Int32(slot), SC_MOD_DEPTH)) ?? 0
            set(on, hasDest && depth > 0 ? 1 : 0, track: t)
        }
    }

    /// The core stages one paste at a time: hands it the next queued sample once the last has landed.
    func pumpPastes() {
        guard !pendingPastes.isEmpty, !core.pastePending else { return }
        let (t, clip) = pendingPastes.removeFirst()
        if core.pasteSample(clip, track: t) { pastedTracks.insert(t) }
    }
}

/// What unsaved changes are measured against: every setting and every tape, without the name or date.
struct SavedState: Equatable {
    let tracks: [ProjectData.Track]
    let globals: [String: Float]
    let samples: [SampleClip?]

    init(_ data: ProjectData, samples: [SampleClip?]) {
        // Whether a tape is there is in `samples` (and a load's tapes may not have reached the core yet).
        // (and its grid, in `samples` too).
        tracks = data.tracks.map { var t = $0; t.hasSample = false; t.take = nil; return t }
        globals = data.globals
        self.samples = samples.map { $0.flatMap { $0.left.isEmpty ? nil : $0 } }
    }
}

extension CoreEngine {
    /// Frames on the track's tape (0 when empty).
    func copySampleFrames(track: Int) -> Int { Int(sc_sample_frames(handle, Int32(track))) }
}

/// What would be lost by closing the app now (the Mac asks before it quits).
enum UnsavedWork: Equatable {
    /// Work in a project that was never saved: saving it needs a name.
    case newProject
    /// Changes to the open project, saved over it.
    case changes(projectName: String)
}

extension AppModel {
    /// Nil when nothing would be lost: no changes since the last save or load, or an untouched new project.
    var unsavedWork: UnsavedWork? {
        guard hasUnsavedChanges else { return nil }
        return currentProject.map { .changes(projectName: $0.name) } ?? .newProject
    }
}
