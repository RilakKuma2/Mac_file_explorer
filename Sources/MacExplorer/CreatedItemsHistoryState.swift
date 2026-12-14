import CryptoKit
import Darwin
import Foundation

/// Fingerprint directory entries without following links, reading file contents
/// or retaining every descendant in the undo stack. Rename changes ctime.
struct CreationSnapshot: Equatable {
    private let digest: SHA256.Digest

    init?(at url: URL) {
        try? self.init(at: url, checkpoint: {})
    }

    init(at url: URL, checkpoint: () throws -> Void) throws {
        var hash = SHA256()
        func record(_ item: URL) throws {
            try checkpoint()
            var info = stat()
            guard item.withUnsafeFileSystemRepresentation({ lstat($0, &info) }) == 0 else {
                throw CocoaError(.fileReadUnknown)
            }
            for number in [UInt64(bitPattern: Int64(info.st_dev)), info.st_ino,
                           UInt64(bitPattern: info.st_size), UInt64(bitPattern: Int64(info.st_mtimespec.tv_sec)),
                           UInt64(info.st_mtimespec.tv_nsec), UInt64(info.st_mode)] {
                withUnsafeBytes(of: number) { hash.update(bufferPointer: $0) }
            }
            if (info.st_mode & S_IFMT) == S_IFDIR {
                let names = try FileManager.default.contentsOfDirectory(atPath: item.path).sorted()
                for name in names {
                    hash.update(data: Data(name.utf8) + Data([0]))
                    try record(item.appendingPathComponent(name, isDirectory: false))
                }
            }
        }
        try record(url)
        digest = hash.finalize()
    }
}

final class CreatedItemsHistoryState {
    private struct StashedItem {
        let original: URL
        let stashed: URL
        let container: URL
    }

    private enum ExpectedItem {
        case emptyDirectory(FileEntryIdentity)
        case tree(CreationSnapshot)

        func matches(_ url: URL) -> Bool {
            switch self {
            case .emptyDirectory(let identity):
                return FileEntryIdentity(at: url) == identity && TransferConflicts.isDirectory(url)
                    && (try? FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty) == true
            case .tree(let expected):
                return CreationSnapshot(at: url) == expected
            }
        }
    }

    private let originalURLs: [URL]
    private let snapshots: [URL: ExpectedItem]
    private var stashedItems: [StashedItem] = []
    private let manager: FileManager
    private var needsRecovery = false

    init(urls: [URL], fileManager: FileManager = .default, recorded: [URL: CreationSnapshot]? = nil,
         expectEmptyDirectory: Bool = false) {
        originalURLs = urls
        if let recorded {
            // Copies always retain the full snapshot, even when initially empty.
            snapshots = recorded.mapValues(ExpectedItem.tree)
        } else {
            snapshots = Dictionary(urls.compactMap { url -> (URL, ExpectedItem)? in
                if expectEmptyDirectory {
                    return FileEntryIdentity(at: url).map { (url, .emptyDirectory($0)) }
                }
                if TransferConflicts.isDirectory(url), let identity = FileEntryIdentity(at: url),
                   (try? fileManager.contentsOfDirectory(atPath: url.path).isEmpty) == true {
                    return (url, .emptyDirectory(identity))
                }
                return CreationSnapshot(at: url).map { (url, .tree($0)) }
            }, uniquingKeysWith: { first, _ in first })
        }
        manager = fileManager
    }

    func undo() throws {
        guard !needsRecovery else { throw FileSystemServiceError.nameConflict }
        guard stashedItems.isEmpty else { return }
        for original in originalURLs {
            guard let expected = snapshots[original],
                  expected.matches(original) else {
                throw FileSystemServiceError.nameConflict
            }
        }
        var moved: [StashedItem] = []
        do {
            for original in originalURLs {
                guard FileSystemService.entryExists(at: original) else {
                    throw CocoaError(.fileNoSuchFile)
                }
                // Keep the undo stash on the item's own volume. For a large
                // paste this stays an atomic rename instead of becoming a full
                // copy to the system temporary directory.
                let container = try manager.url(
                    for: .itemReplacementDirectory,
                    in: .userDomainMask,
                    appropriateFor: original,
                    create: true
                )
                let stashed = container.appendingPathComponent(
                    UUID().uuidString,
                    isDirectory: original.hasDirectoryPath
                )
                do {
                    try manager.moveItem(at: original, to: stashed)
                } catch {
                    try? manager.removeItem(at: container)
                    throw error
                }
                moved.append(StashedItem(original: original, stashed: stashed, container: container))
            }
            // Catch changes made between the preflight and the last rename.
            for item in moved where snapshots[item.original]?.matches(item.stashed) != true {
                throw FileSystemServiceError.nameConflict
            }
            stashedItems = moved
        } catch {
            var preserved: [URL] = []
            for item in moved.reversed() {
                do {
                    try manager.moveItem(at: item.stashed, to: item.original)
                    try? manager.removeItem(at: item.container)
                } catch {
                    preserved.append(item.stashed)
                }
            }
            if !preserved.isEmpty {
                needsRecovery = true
                throw FileRecoveryError(underlyingError: error, preservedURLs: preserved)
            }
            throw error
        }
    }

    func redo() throws {
        guard !needsRecovery else { throw FileSystemServiceError.nameConflict }
        guard !stashedItems.isEmpty else { return }
        let items = stashedItems
        var restored: [StashedItem] = []
        do {
            for item in items {
                guard !FileSystemService.entryExists(at: item.original) else {
                    throw FileSystemServiceError.nameConflict
                }
                try manager.moveItem(at: item.stashed, to: item.original)
                restored.append(item)
            }
            stashedItems.removeAll(keepingCapacity: true)
            for item in items { try? manager.removeItem(at: item.container) }
        } catch {
            var preserved: [URL] = []
            for item in restored.reversed() {
                do { try manager.moveItem(at: item.original, to: item.stashed) }
                catch { preserved.append(item.original) }
            }
            if !preserved.isEmpty {
                needsRecovery = true
                preserved += items.filter { FileSystemService.entryExists(at: $0.stashed) }.map(\.stashed)
                throw FileRecoveryError(underlyingError: error, preservedURLs: preserved)
            }
            throw error
        }
    }

    deinit {
        guard !needsRecovery, !stashedItems.isEmpty else { return }
        let items = stashedItems
        let expected = snapshots
        let fileManager = manager
        DispatchQueue.global(qos: .utility).async {
            for item in items {
                // A writer may still have the file open while it is stashed.
                guard let snapshot = expected[item.original], snapshot.matches(item.stashed) else {
                    try? fileManager.trashItem(at: item.stashed, resultingItemURL: nil)
                    continue
                }
                if case .emptyDirectory = snapshot {
                    // A late writer may hold a directory descriptor. Only remove
                    // an empty directory, even after the last contents check.
                    if item.stashed.withUnsafeFileSystemRepresentation({ rmdir($0) }) != 0 {
                        try? fileManager.trashItem(at: item.stashed, resultingItemURL: nil)
                    }
                    _ = item.container.withUnsafeFileSystemRepresentation { rmdir($0) }
                } else {
                    try? fileManager.removeItem(at: item.container)
                }
            }
        }
    }
}
