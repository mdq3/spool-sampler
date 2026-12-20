import Foundation
import Testing
@testable import Spool

/// The zip a `.spoolz` is: written stored, read stored or deflated, nothing written outside the folder.
@Suite struct ZipArchiveTests {
    private func temp(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("zip-\(UUID().uuidString)/\(name)")
    }

    private func makeFolder() throws -> URL {
        let folder = temp("Song.spool")
        let fm = FileManager.default
        try fm.createDirectory(at: folder.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try Data("{\"a\":1}".utf8).write(to: folder.appendingPathComponent("project.json"))
        try Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 * 7) }).write(to: folder.appendingPathComponent("track1.caf"))
        try Data().write(to: folder.appendingPathComponent("sub/empty"))
        return folder
    }

    @Test func roundTrip() throws {
        let folder = try makeFolder()
        let archive = temp("Song.spoolz")
        try ZipArchive.zip(folder: folder, to: archive)
        let out = temp("out")
        let tops = try ZipArchive.unzip(archive, into: out)
        #expect(tops.map(\.lastPathComponent) == ["Song.spool"])
        for file in ["project.json", "track1.caf", "sub/empty"] {
            #expect(try Data(contentsOf: out.appendingPathComponent("Song.spool/\(file)"))
                == Data(contentsOf: folder.appendingPathComponent(file)))
        }
    }

    /// A zip the system makes (deflated: how a folder is zipped to send it) reads back.
    @Test func readsADeflatedZip() throws {
        let folder = try makeFolder()
        var made: URL?
        var failure: NSError?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &failure) { zipped in
            let copy = temp("system.zip")
            try? FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.copyItem(at: zipped, to: copy)
            made = copy
        }
        let archive = try #require(made)
        let out = temp("out")
        try ZipArchive.unzip(archive, into: out)
        #expect(try Data(contentsOf: out.appendingPathComponent("Song.spool/track1.caf"))
            == Data(contentsOf: folder.appendingPathComponent("track1.caf")))
    }

    @Test func refusesWhatIsNotAZip() throws {
        let junk = temp("junk.spoolz")
        try FileManager.default.createDirectory(at: junk.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a zip at all, not even close".utf8).write(to: junk)
        #expect(throws: ZipArchive.Failure.self) { try ZipArchive.unzip(junk, into: temp("out")) }
    }

    @Test func crcMatchesTheStandard() {
        #expect(ZipArchive.crc32(Data("123456789".utf8)) == 0xCBF4_3926)
    }
}
