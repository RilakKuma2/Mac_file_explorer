import Foundation

/// The item at a reused path must never be mistaken for the one we moved.
final class MovedItemsHistoryState {
    typealias Move = (current: URL, original: URL)
    let moves: [Move]
    private var identities: [FileEntryIdentity?]
    private var undone = false

    init(_ entries: [Move], recorded: [URL: FileEntryIdentity]? = nil) {
        let changed = entries.filter { $0.current.standardizedFileURL.path != $0.original.standardizedFileURL.path }
        moves = changed
        identities = changed.map { move in
            if let recorded { return recorded[move.current] }
            return FileEntryIdentity(at: move.current)
        }
    }

    func apply(undo: Bool, using service: FileSystemService) throws {
        guard undo != undone else { throw FileSystemServiceError.nameConflict }
        let changes: [Move] = undo ? moves : moves.map { ($0.original, $0.current) }
        for (move, expected) in zip(changes, identities) {
            guard let expected, FileEntryIdentity(at: move.current) == expected else {
                throw FileSystemServiceError.nameConflict
            }
        }
        try service.undoMoves(changes)
        // A cross-volume move creates a new entry.
        identities = changes.map { FileEntryIdentity(at: $0.original) }
        undone = undo
    }
}
