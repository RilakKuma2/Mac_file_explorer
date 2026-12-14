import Foundation

/// Build away from the requested name. Cancellation never deletes an existing archive.
final class ArchiveOutputTransaction {
    let outputURL: URL
    private let destination: URL
    private let container: URL
    private var originalRevision: FileEntryRevision?
    private let manager: FileManager
    private var preserveForRecovery = false

    init(destination: URL, replacing: Bool, approval: FileEntryRevision? = nil, fileManager: FileManager = .default) throws {
        self.destination = destination
        manager = fileManager
        originalRevision = FileEntryRevision(at: destination)
        if let approval, originalRevision != approval { throw FileSystemServiceError.nameConflict }
        if originalRevision != nil && !replacing { throw FileSystemServiceError.nameConflict }
        if let values = try? destination.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
           values.isDirectory == true, values.isSymbolicLink != true {
            throw FileSystemServiceError.nameConflict
        }
        container = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                        appropriateFor: destination, create: true)
        outputURL = container.appendingPathComponent(destination.lastPathComponent)
    }

    func commit() throws {
        guard FileEntryRevision(at: destination) == originalRevision else {
            throw FileSystemServiceError.nameConflict
        }
        guard FileSystemService.entryExists(at: outputURL) else { throw CocoaError(.fileNoSuchFile) }
        let backup = container.appendingPathComponent("previous-" + UUID().uuidString)
        if originalRevision != nil { try manager.moveItem(at: destination, to: backup) }
        let saved = FileEntryRevision(at: backup)
        do {
            if let originalRevision {
                guard let saved, originalRevision.matchesAfterRename(saved) else {
                    throw FileSystemServiceError.nameConflict
                }
            }
            try manager.moveItem(at: outputURL, to: destination)
        } catch {
            if originalRevision != nil {
                do {
                    try manager.moveItem(at: backup, to: destination)
                    if let originalRevision, let restored = FileEntryRevision(at: destination),
                       originalRevision.matchesAfterRename(restored) {
                        self.originalRevision = restored
                    }
                }
                catch {
                    preserveForRecovery = true
                    throw FileRecoveryError(underlyingError: error, preservedURLs: [backup, outputURL])
                }
            }
            throw error
        }
        if let saved, FileEntryRevision(at: backup) != saved {
            preserveForRecovery = true
            throw FileRecoveryError(underlyingError: FileSystemServiceError.nameConflict,
                                    preservedURLs: [backup, destination])
        }
        try? manager.removeItem(at: container)
    }

    deinit {
        if !preserveForRecovery { try? manager.removeItem(at: container) }
    }
}
