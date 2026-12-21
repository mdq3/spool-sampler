import Foundation
import os

private let log = Logger(subsystem: "com.mdq3.spool", category: "projects")

/// Projects in iCloud Drive: the store's folder is the Spool folder of iCloud Drive (the container's Documents, shown
/// as "Spool" by `NSUbiquitousContainers` in Info.plist), on every device signed in to the same account; the device's
/// own folder while it isn't. iOS first brings in the projects it kept on the device (`moveLocalProjectsToICloud`),
/// keeping the originals aside. Reads and writes are coordinated (`NSFileCoordinator`), so iCloud never syncs half a
/// save; a project not on this device yet is listed (`ProjectInfo.isDownloaded`), downloaded in the background and
/// when opened; a project changed on two devices at once keeps both, the other as a copy named for its device.
extension ProjectStore {
    static let iCloudContainer = "iCloud.com.mdq3.spool"

    /// The store in iCloud Drive, or nil when the device isn't signed in to iCloud (or has iCloud Drive off). Its
    /// device notes stay in the device's own folder. Asks the system off the main thread: it can take a while.
    static func iCloud() async -> ProjectStore? {
        await Task.detached { () -> ProjectStore? in
            let fm = FileManager.default
            guard let container = fm.url(forUbiquityContainerIdentifier: iCloudContainer) else { return nil }
            let documents = container.appendingPathComponent("Documents", isDirectory: true)
            do {
                try fm.createDirectory(at: documents, withIntermediateDirectories: true)
            } catch {
                return nil
            }
            return ProjectStore(directory: documents, stateDirectory: standard.stateDirectory, isInICloud: true)
        }.value
    }

    /// Where the projects kept on the device go once they are in iCloud: aside, never deleted.
    static var movedToICloudFolder: URL {
        standard.directory.deletingLastPathComponent().appendingPathComponent("Projects moved to iCloud", isDirectory: true)
    }

    // MARK: Placeholders (iOS)

    /// iOS lists a file in iCloud but not on the device as a hidden placeholder: `.Name.spool.icloud`.
    static func placeholder(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
    }

    /// The project a placeholder stands for, or nil if `url` isn't a project's placeholder.
    static func project(ofPlaceholder url: URL) -> URL? {
        let name = url.lastPathComponent
        guard name.hasPrefix("."), url.pathExtension == "icloud" else { return nil }
        let real = String(name.dropFirst().dropLast(".icloud".count))
        guard (real as NSString).pathExtension == fileExtension else { return nil }
        return url.deletingLastPathComponent().appendingPathComponent(real, isDirectory: true)
    }

    // MARK: Coordinated access

    /// Runs `body` on `url` as a coordinated read: it waits for iCloud to finish writing it (and fetches it first).
    static func coordinated<T>(reading url: URL, _ body: (URL) throws -> T) throws -> T {
        var result: Result<T, Error>?
        var failure: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &failure) { url in
            result = Result { try body(url) }
        }
        if let failure { throw failure }
        return try result!.get()
    }

    /// Runs `body` on `url` as a coordinated write (a save, a copy in, a delete): iCloud syncs it whole, after.
    static func coordinated(writing url: URL, options: NSFileCoordinator.WritingOptions,
                            _ body: (URL) throws -> Void) throws {
        var result: Result<Void, Error>?
        var failure: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: options, error: &failure) { url in
            result = Result { try body(url) }
        }
        if let failure { throw failure }
        try result!.get()
    }

    // MARK: Downloads

    enum DownloadFailure: LocalizedError {
        case timedOut
        var errorDescription: String? { "The project hasn't finished downloading from iCloud. Try again in a moment." }
    }

    /// Waits for a project in iCloud to be on this device, downloading it (nothing for a project that is, or isn't in
    /// iCloud). Gives up after `timeout` seconds.
    static func download(_ url: URL, timeout: TimeInterval = 120) async throws {
        let fm = FileManager.default
        guard fm.isUbiquitousItem(at: url) || fm.fileExists(atPath: placeholder(for: url).path) else { return }
        let started = Date()
        var item = url
        while true {
            item.removeAllCachedResourceValues()
            let status = try? item.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
                .ubiquitousItemDownloadingStatus
            if status == .current || (status == nil && fm.fileExists(atPath: url.path)) { return }
            try? fm.startDownloadingUbiquitousItem(at: url)
            if Date().timeIntervalSince(started) > timeout { throw DownloadFailure.timedOut }
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    /// Starts downloading the listed projects not yet on this device, so they open at once later.
    func downloadAll(_ projects: [ProjectInfo]) {
        for p in projects where !p.isDownloaded { try? FileManager.default.startDownloadingUbiquitousItem(at: p.id) }
    }

    // MARK: Conflicts

    /// A project saved on two devices before either got the other's save: iCloud keeps one and lists the others as
    /// conflict versions. Each becomes a project of its own ("Jam (iPhone)"), so nothing is lost. Returns how many.
    @discardableResult
    func keepConflictingVersions(of projects: [ProjectInfo]) -> Int {
        var kept = 0
        for p in projects where p.isDownloaded {
            guard let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: p.id), !versions.isEmpty else {
                continue
            }
            for version in versions {
                let device = version.localizedNameOfSavingComputer ?? "other device"
                let copy = newLocation(named: "\(p.name) (\(device))")
                do {
                    try Self.coordinated(writing: copy, options: .forReplacing) { dest in
                        try FileManager.default.copyItem(at: version.url, to: dest)
                    }
                    version.isResolved = true
                    kept += 1
                } catch {
                    continue // left unresolved: tried again on the next look
                }
            }
            try? NSFileVersion.removeOtherVersionsOfItem(at: p.id)
        }
        return kept
    }

    // MARK: Bringing in the device's projects

    /// Copies each project in `local`'s folder into this store (numbered if its name is taken), then moves the
    /// original into `aside` (never deleting it). The project open last is then the copy. Returns the copies made.
    @discardableResult
    func bringIn(from local: ProjectStore, keepingOriginalsIn aside: URL) -> [URL] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: local.directory, includingPropertiesForKeys: nil) else {
            return []
        }
        _ = local.list() // older UUID folders made into packages first
        let last = local.lastOpened.map { ProjectInfo(id: $0, name: "", modified: .now).id }
        var copies: [URL] = []
        let projects = ((try? fm.contentsOfDirectory(at: local.directory, includingPropertiesForKeys: nil)) ?? items)
            .filter { $0.pathExtension == Self.fileExtension && !$0.lastPathComponent.hasPrefix(".") }
        for original in projects {
            let copy = newLocation(named: Self.name(of: original))
            do {
                try Self.coordinated(writing: copy, options: .forReplacing) { dest in
                    try fm.copyItem(at: original, to: dest)
                }
            } catch {
                continue // stays on the device: tried again next launch
            }
            copies.append(copy)
            let wasLast = last == ProjectInfo(id: original, name: "", modified: .now).id
            try? fm.createDirectory(at: aside, withIntermediateDirectories: true)
            let kept = ProjectStore(directory: aside).newLocation(named: Self.name(of: original))
            if (try? fm.moveItem(at: original, to: kept)) == nil {
                try? fm.removeItem(at: copy) // couldn't set the original aside: keep one copy, the device's
                copies.removeLast()
                continue
            }
            if wasLast { setLastOpened(copy) }
        }
        return copies
    }
}

/// Watches the iCloud Spool folder for what other devices change (new, saved, renamed, deleted projects) and calls
/// `changed` on the main thread, at most a few times a second.
@MainActor
final class ICloudWatch {
    private let query = NSMetadataQuery()
    private var observers: [NSObjectProtocol] = []
    private var pending = false
    private let changed: @MainActor () -> Void

    init(changed: @escaping @MainActor () -> Void) {
        self.changed = changed
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        query.predicate = NSPredicate(format: "%K LIKE '*.\(ProjectStore.fileExtension)'", NSMetadataItemFSNameKey)
        for name in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: query, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.schedule() }
            })
        }
        query.start()
    }

    isolated deinit {
        query.stop()
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    private func schedule() {
        guard !pending else { return }
        pending = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            pending = false
            changed()
        }
    }
}

extension AppModel {
    /// Moves to the projects in iCloud Drive, when signed in: iOS first brings in the projects kept on the device. Then
    /// keeps the list in step with other devices. Before reopening the last project (which may have moved in).
    func useICloud() async {
        guard let cloud = await ProjectStore.iCloud() else {
            log.notice("iCloud: not available, projects stay on this device")
            return
        }
        if movesLocalProjectsToICloud {
            let local = projectStore
            let aside = ProjectStore.movedToICloudFolder
            let copies = await Task.detached { cloud.bringIn(from: local, keepingOriginalsIn: aside) }.value
            log.notice("iCloud: brought in \(copies.count) project(s) from this device")
        }
        projectStore = cloud
        projectsInICloud = true
        refreshProjects()
        log.notice("iCloud: \(self.projects.count) project(s), \(self.projects.filter { !$0.isDownloaded }.count) not downloaded")
        iCloudWatch = ICloudWatch { [weak self] in self?.syncICloud() }
    }

    /// After a change in iCloud: conflicts kept as copies, projects not on this device fetched, the list redone.
    func syncICloud() {
        let store = projectStore
        let listed = projects
        Task {
            let kept = await Task.detached { () -> Int in
                defer { store.downloadAll(listed) }
                return store.keepConflictingVersions(of: listed)
            }.value
            if kept > 0 { log.notice("iCloud: kept \(kept) conflicting version(s) as copies") }
            refreshProjects()
        }
    }
}
