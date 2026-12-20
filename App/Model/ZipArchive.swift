import Compression
import Foundation

/// A folder as one zip file, and back: what a `.spoolz` is (a project package, zipped). Written "stored" (the tapes are
/// Apple Lossless already, so squeezing gains next to nothing); read stored or deflated (a zip made by another tool).
/// Plain zip, so any unzip tool opens one too. No zip64: a project stays well under 4 GB.
enum ZipArchive {
    enum Failure: LocalizedError {
        case notAZip, unsupported, damaged, tooLarge

        var errorDescription: String? {
            switch self {
            case .notAZip, .damaged: "The file isn't a Spool project archive, or it is damaged."
            case .unsupported: "The archive is packed in a way Spool can't read."
            case .tooLarge: "The project is too large to share as one file."
            }
        }
    }

    // MARK: Writing

    /// Zips the folder's files (and its empty folders) into `archive`, under the folder's own name.
    static func zip(folder: URL, to archive: URL) throws {
        let fm = FileManager.default
        let root = folder.lastPathComponent
        var entries: [(path: String, data: Data?)] = [(root + "/", nil)]
        let keys: [URLResourceKey] = [.isDirectoryKey]
        guard let walk = fm.enumerator(at: folder, includingPropertiesForKeys: keys) else { throw Failure.notAZip }
        let base = folder.standardizedFileURL.resolvingSymlinksInPath().path
        var found: [(String, Bool, URL)] = []
        for case let url as URL in walk {
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard path.hasPrefix(base + "/") else { continue }
            let relative = String(path.dropFirst(base.count + 1))
            let isDir = (try? url.resourceValues(forKeys: Set(keys)))?.isDirectory ?? false
            found.append((relative, isDir, url))
        }
        for (relative, isDir, url) in found.sorted(by: { $0.0 < $1.0 }) {
            entries.append(isDir ? (root + "/" + relative + "/", nil) : (root + "/" + relative, try Data(contentsOf: url)))
        }

        var out = Data()
        var central = Data()
        for entry in entries {
            let name = Data(entry.path.utf8)
            let body = entry.data ?? Data()
            let crc = crc32(body)
            guard out.count < Int(UInt32.max) - body.count - 1024 else { throw Failure.tooLarge }
            let offset = UInt32(out.count)
            // Local header: stored, UTF-8 names (bit 11), no date (1980-01-01).
            out.append(le32(0x0403_4B50)); out.append(le16(20)); out.append(le16(0x0800)); out.append(le16(0))
            out.append(le16(0)); out.append(le16(0x21))
            out.append(le32(crc)); out.append(le32(UInt32(body.count))); out.append(le32(UInt32(body.count)))
            out.append(le16(UInt16(name.count))); out.append(le16(0))
            out.append(name); out.append(body)
            // Its central directory entry.
            central.append(le32(0x0201_4B50)); central.append(le16(0x0314)); central.append(le16(20))
            central.append(le16(0x0800)); central.append(le16(0)); central.append(le16(0)); central.append(le16(0x21))
            central.append(le32(crc)); central.append(le32(UInt32(body.count))); central.append(le32(UInt32(body.count)))
            central.append(le16(UInt16(name.count))); central.append(le16(0)); central.append(le16(0))
            central.append(le16(0)); central.append(le16(0))
            let mode: UInt32 = entry.data == nil ? 0o040755 : 0o100644
            central.append(le32(mode << 16 | (entry.data == nil ? 0x10 : 0)))
            central.append(le32(offset)); central.append(name)
        }
        let centralOffset = UInt32(out.count)
        out.append(central)
        out.append(le32(0x0605_4B50)); out.append(le16(0)); out.append(le16(0))
        out.append(le16(UInt16(entries.count))); out.append(le16(UInt16(entries.count)))
        out.append(le32(UInt32(central.count))); out.append(le32(centralOffset)); out.append(le16(0))
        try fm.createDirectory(at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
        try out.write(to: archive, options: .atomic)
    }

    // MARK: Reading

    /// Unzips `archive` into `folder` (made if missing); returns the top-level items it put there.
    @discardableResult
    static func unzip(_ archive: URL, into folder: URL) throws -> [URL] {
        let zip = try Data(contentsOf: archive, options: .mappedIfSafe)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        // The end of central directory record: within the last 64 KB (its comment) + 22 bytes.
        guard zip.count >= 22 else { throw Failure.notAZip }
        var end = -1
        var i = zip.count - 22
        while i >= max(0, zip.count - 22 - 65_535) {
            if zip.u32(i) == 0x0605_4B50 { end = i; break }
            i -= 1
        }
        guard end >= 0 else { throw Failure.notAZip }
        let count = Int(zip.u16(end + 10))
        var p = Int(zip.u32(end + 16))
        var tops: [String] = []
        let base = folder.standardizedFileURL.path
        for _ in 0..<count {
            guard p + 46 <= zip.count, zip.u32(p) == 0x0201_4B50 else { throw Failure.damaged }
            let method = zip.u16(p + 10)
            let crc = zip.u32(p + 16)
            let packed = Int(zip.u32(p + 20)), size = Int(zip.u32(p + 24))
            let nameLength = Int(zip.u16(p + 28)), extra = Int(zip.u16(p + 30)), comment = Int(zip.u16(p + 32))
            let local = Int(zip.u32(p + 42))
            guard p + 46 + nameLength <= zip.count else { throw Failure.damaged }
            let name = String(decoding: zip.subdata(in: p + 46 ..< p + 46 + nameLength), as: UTF8.self)
            p += 46 + nameLength + extra + comment
            // macOS's Finder adds resource forks under __MACOSX: not the project's.
            if name.hasPrefix("__MACOSX/") || name.isEmpty { continue }
            let dest = folder.appendingPathComponent(name)
            // Nothing outside the folder ("../", absolute paths).
            guard !name.hasPrefix("/"), dest.standardizedFileURL.path.hasPrefix(base + "/") else { throw Failure.damaged }
            let top = String(name.split(separator: "/").first ?? "")
            if !tops.contains(top) { tops.append(top) }
            if name.hasSuffix("/") {
                try fm.createDirectory(at: dest, withIntermediateDirectories: true)
                continue
            }
            guard local + 30 <= zip.count, zip.u32(local) == 0x0403_4B50 else { throw Failure.damaged }
            let start = local + 30 + Int(zip.u16(local + 26)) + Int(zip.u16(local + 28))
            guard start + packed <= zip.count else { throw Failure.damaged }
            let raw = zip.subdata(in: start ..< start + packed)
            let body: Data
            switch method {
            case 0: body = raw
            case 8: body = try inflate(raw, size: size)
            default: throw Failure.unsupported
            }
            guard body.count == size, crc32(body) == crc else { throw Failure.damaged }
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try body.write(to: dest)
        }
        return tops.map { folder.appendingPathComponent($0) }
    }

    private static func inflate(_ data: Data, size: Int) throws -> Data {
        guard size > 0 else { return Data() }
        var out = Data(count: size)
        let written = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, size,
                                          src.bindMemory(to: UInt8.self).baseAddress!, data.count, nil,
                                          COMPRESSION_ZLIB) // raw deflate, as zip has it
            }
        }
        guard written == size else { throw Failure.damaged }
        return out
    }

    // MARK: Bytes

    private static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { bytes in
            for b in bytes { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        }
        return c ^ 0xFFFF_FFFF
    }

    private static func le16(_ v: UInt16) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    private static func le32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
}

private extension Data {
    func u16(_ i: Int) -> UInt16 { UInt16(self[startIndex + i]) | UInt16(self[startIndex + i + 1]) << 8 }
    func u32(_ i: Int) -> UInt32 { UInt32(u16(i)) | UInt32(u16(i + 2)) << 16 }
}
