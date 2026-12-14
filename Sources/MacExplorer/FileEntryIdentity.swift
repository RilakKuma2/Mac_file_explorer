import Darwin
import Foundation

/// Identity of the directory entry itself, including dangling symbolic links.
struct FileEntryIdentity: Hashable {
    let device: dev_t
    let inode: ino_t

    init?(at url: URL) {
        var value = stat()
        guard url.path.withCString({ lstat($0, &value) }) == 0 else { return nil }
        device = value.st_dev
        inode = value.st_ino
    }
}

/// Overwrite approval applies to a particular revision, even for in-place writes.
struct FileEntryRevision: Equatable {
    private let device: dev_t
    private let inode: ino_t
    private let size: off_t
    private let mode: mode_t
    private let modifiedSeconds: Int
    private let modifiedNanos: Int
    private let changedSeconds: Int
    private let changedNanos: Int

    init?(at url: URL) {
        var value = stat()
        guard url.withUnsafeFileSystemRepresentation({ lstat($0, &value) }) == 0 else { return nil }
        device = value.st_dev
        inode = value.st_ino
        size = value.st_size
        mode = value.st_mode
        modifiedSeconds = value.st_mtimespec.tv_sec
        modifiedNanos = value.st_mtimespec.tv_nsec
        changedSeconds = value.st_ctimespec.tv_sec
        changedNanos = value.st_ctimespec.tv_nsec
    }

    var byteCount: Int64? { (mode & S_IFMT) == S_IFDIR ? nil : size }
    var modificationDate: Date { Date(timeIntervalSince1970: TimeInterval(modifiedSeconds)) }

    // The rename itself may update ctime. Capture it again for subsequent checks.
    func matchesAfterRename(_ other: Self) -> Bool {
        device == other.device && inode == other.inode && size == other.size && mode == other.mode
            && modifiedSeconds == other.modifiedSeconds && modifiedNanos == other.modifiedNanos
    }
}

struct FileRecoveryError: LocalizedError {
    let underlyingError: Error
    let preservedURLs: [URL]

    var errorDescription: String? {
        L10n.text("The operation could not be fully rolled back. Files were preserved at:") + "\n"
            + preservedURLs.map(\.path).joined(separator: "\n")
            + "\n" + underlyingError.localizedDescription
    }
}
