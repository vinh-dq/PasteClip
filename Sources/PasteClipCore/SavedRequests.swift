import Foundation

extension URLSession {
    /// For whatever carries a key or the user's text. macOS keeps what goes over `.shared` in a file, unencrypted: the
    /// request with its key, and the answer.
    static let unsaved = URLSession(configuration: .ephemeral)
}

/// The requests macOS keeps for the app, in its folder in Caches.
public enum SavedRequests {
    /// Nothing is written there from now on, and what versions up to 2.8.0 left, API keys among it, is removed. Call it before the
    /// first request: macOS opens the file then.
    public static func stop() {
        URLCache.shared = URLCache(memoryCapacity: 4 << 20, diskCapacity: 0)
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        remove(from: caches.appendingPathComponent(Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName, isDirectory: true))
    }

    /// Only these: macOS keeps its prepared models for reading text beside them, slow to make again.
    static func remove(from folder: URL) {
        for name in ["Cache.db", "Cache.db-wal", "Cache.db-shm", "fsCachedData"] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}
