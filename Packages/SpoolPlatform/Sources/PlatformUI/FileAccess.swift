import Foundation

/// Remembering a file across launches. On macOS the app is sandboxed and may only reopen a file the user chose (in a
/// Save or Open dialog, or Finder) through a security-scoped bookmark; on iOS a plain bookmark does.
public enum FileAccess {
    /// A bookmark for `url`, to keep (nil if one can't be made).
    public static func bookmark(_ url: URL) -> Data? {
        #if os(macOS)
        let options: URL.BookmarkCreationOptions = [.withSecurityScope]
        #else
        let options: URL.BookmarkCreationOptions = []
        #endif
        return (try? url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil))
            ?? (try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil))
    }

    /// The file a bookmark points at, wherever it has moved to (nil if it is gone), with the sandbox's access to it
    /// started and kept for the app's life (the file can then be read and written by any URL to it).
    public static func resolve(_ bookmark: Data) -> URL? {
        #if os(macOS)
        let options: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutUI]
        #else
        let options: URL.BookmarkResolutionOptions = [.withoutUI]
        #endif
        var stale = false
        guard let url = (try? URL(resolvingBookmarkData: bookmark, options: options, relativeTo: nil,
                                  bookmarkDataIsStale: &stale))
                ?? (try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil,
                             bookmarkDataIsStale: &stale)) else { return nil }
        _ = url.startAccessingSecurityScopedResource()
        return url
    }
}
