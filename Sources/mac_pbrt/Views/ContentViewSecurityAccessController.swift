import Foundation
import SwiftUI

// MARK: - Security Scoped Access Controller

final class SecurityScopedAccessController: ObservableObject {
    static let bookmarkStorageKey = "securityScopedBookmarks"
    var activeScopes: [URL: Int] = [:]
    var bookmarkDataByURL: [URL: Data] = [:]

    func restorePersistedAccess() {
        guard let bookmarkDataList = UserDefaults.standard.array(forKey: Self.bookmarkStorageKey) as? [Data] else { return }
        var restoredDataByURL: [URL: Data] = [:]
        for data in bookmarkDataList {
            var isStale = false
            guard let resolvedURL = try? URL(
                resolvingBookmarkData: data, options: [.withSecurityScope],
                relativeTo: nil, bookmarkDataIsStale: &isStale
            ) else { continue }
            let key = resolvedURL.standardizedFileURL
            guard key.startAccessingSecurityScopedResource() else { continue }
            activeScopes[key] = 1
            if isStale, let refreshed = try? key.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) {
                restoredDataByURL[key] = refreshed
            } else {
                restoredDataByURL[key] = data
            }
        }
        bookmarkDataByURL = restoredDataByURL
        persistBookmarks()
    }

    func hasAccess(to url: URL) -> Bool {
        let key = url.standardizedFileURL
        if activeScopes[key] != nil { return true }
        for grantedURL in activeScopes.keys {
            if key.pathComponents.starts(with: grantedURL.pathComponents) { return true }
        }
        return false
    }

    func grantAccess(to url: URL, persistBookmark: Bool = true) -> Bool {
        let key = url.standardizedFileURL
        if let count = activeScopes[key] {
            activeScopes[key] = count + 1
            return true
        }
        let granted = key.startAccessingSecurityScopedResource()
        if granted {
            activeScopes[key] = 1
            if persistBookmark,
               let bookmark = try? key.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) {
                bookmarkDataByURL[key] = bookmark
                persistBookmarks()
            }
        }
        return granted
    }

    func persistBookmarks() {
        UserDefaults.standard.set(Array(bookmarkDataByURL.values), forKey: Self.bookmarkStorageKey)
    }

    deinit {
        for (url, count) in activeScopes {
            for _ in 0..<count { url.stopAccessingSecurityScopedResource() }
        }
    }
}

