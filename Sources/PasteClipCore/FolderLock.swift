import Foundation

/// Held by the PasteClip that uses a data folder, so that a second copy of the app (one in Downloads, one in Applications)
/// doesn't write over its history. macOS lets go of it when the app ends, however it ends.
public final class FolderLock {
    private let file: Int32

    /// Nil if another PasteClip has the folder, also after `seconds`: one that is just quitting takes a moment.
    public init?(_ folder: URL, waiting seconds: TimeInterval = 2) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Not handed on to the helpers the app starts, which could outlive it.
        file = open(folder.appendingPathComponent(".lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        let end = Date().addingTimeInterval(seconds)
        // Where a folder can't be locked at all, the app works as it did without.
        while file >= 0, flock(file, LOCK_EX | LOCK_NB) != 0, errno == EWOULDBLOCK {
            guard Date() < end else {
                close(file)
                return nil
            }
            usleep(100_000)
        }
    }

    deinit { if file >= 0 { close(file) } }
}
