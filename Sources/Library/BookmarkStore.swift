// ReChord for iOS/iPadOS — GNU GPL-3.0
// See LICENSE and NOTICE for full license text and upstream credits.

import Foundation

public enum BookmarkError: Error, LocalizedError {
    case bookmarkCreationFailed
    case bookmarkResolutionFailed
    case securityScopeDenied

    public var errorDescription: String? {
        switch self {
        case .bookmarkCreationFailed:
            return "Could not create a persistent Files bookmark for this item."
        case .bookmarkResolutionFailed:
            return "The linked file or folder could not be found. It may have been moved or deleted."
        case .securityScopeDenied:
            return "iOS denied security-scoped access to the selected file or folder."
        }
    }
}

/// Manages iOS security-scoped bookmarks for files and folders imported from the Files app.
public enum BookmarkStore {
    public struct ResolvedURL: Sendable {
        public let url: URL
        public let refreshedBookmarkData: Data?
    }

    /// Creates a persistent bookmark while holding security-scoped access when required.
    public static func makeBookmark(for url: URL) throws -> Data {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        do {
            return try url.bookmarkData(
                options: .minimalBookmark,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            throw BookmarkError.bookmarkCreationFailed
        }
    }

    /// Resolves a stored bookmark into a usable URL, refreshing stale bookmark data if needed.
    public static func resolve(_ bookmarkData: Data) throws -> ResolvedURL {
        var isStale = false
        let url: URL
        do {
            url = try URL(
                resolvingBookmarkData: bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
        } catch {
            throw BookmarkError.bookmarkResolutionFailed
        }

        var refreshed: Data?
        if isStale {
            refreshed = try? makeBookmark(for: url)
        }
        return ResolvedURL(url: url, refreshedBookmarkData: refreshed)
    }

    /// Runs `body` while holding security-scoped access to `url` (automatically released on exit).
    public static func withScopedAccess<T>(to url: URL, _ body: (URL) throws -> T) throws -> T {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        return try body(url)
    }

    /// Async variant for `AVAsset` and background indexing operations.
    public static func withScopedAccess<T>(to url: URL, _ body: (URL) async throws -> T) async throws -> T {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        return try await body(url)
    }
}
