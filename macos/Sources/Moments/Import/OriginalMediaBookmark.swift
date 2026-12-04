import Foundation
import MomentsCore

enum OriginalMediaBookmark {
    static let pathFallbackPrefix = "moments-path-fallback:\u{0}"

    /// Never mounts a disk and never shows a dialog: a photo on a disk
    /// image someone ejected, a drive that was unplugged or a network share
    /// that isn't mounted can't be resolved until the disk is back (see
    /// `isOnDisconnectedDisk`). Without these options macOS quietly attaches
    /// an ejected disk image again, or asks to connect to a server, whenever
    /// a thumbnail or the viewer reads the photo.
    static let resolutionOptions: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]

    /// The sandbox's security scope, which only macOS has: on iOS a bookmark
    /// is made and resolved without one.
    #if os(macOS)
    static let securityScopedResolution: URL.BookmarkResolutionOptions = .withSecurityScope
    static let securityScopedCreation: URL.BookmarkCreationOptions = .withSecurityScope
    #else
    static let securityScopedResolution: URL.BookmarkResolutionOptions = []
    static let securityScopedCreation: URL.BookmarkCreationOptions = []
    #endif

    static func resolve(_ data: Data) throws -> (url: URL, isStale: Bool) {
        if let path = fallbackPath(data) {
            return (URL(fileURLWithPath: path), false)
        }
        var isStale = false
        let url: URL
        do {
            url = try URL(
                resolvingBookmarkData: data,
                options: resolutionOptions.union(securityScopedResolution),
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
        } catch {
            url = try URL(
                resolvingBookmarkData: data,
                options: resolutionOptions,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
        }
        return (url, isStale)
    }

    /// Whether the photo can't be read because the disk it was imported
    /// from isn't connected now. Reads only what the bookmark recorded and
    /// which disks are mounted; touches no disk.
    static func isOnDisconnectedDisk(_ data: Data?) -> Bool {
        guard let data, let path = recordedPath(data) else { return false }
        return DiskVolumes.isDisconnected(path: path, mountedVolumes: mountedVolumes())
    }

    /// Where the file was when the bookmark was made.
    static func recordedPath(_ data: Data) -> String? {
        if let path = fallbackPath(data) { return path }
        let values = URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: data)
        return values?.path
    }

    /// The mount points of the disks connected now.
    static func mountedVolumes() -> Set<String> {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []
        return Set(urls.map(\.standardizedFileURL.path))
    }

    private static func fallbackPath(_ data: Data) -> String? {
        guard let value = String(data: data, encoding: .utf8), value.hasPrefix(pathFallbackPrefix) else { return nil }
        return String(value.dropFirst(pathFallbackPrefix.count))
    }
}
