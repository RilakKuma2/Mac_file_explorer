import AppKit
import Foundation
import Testing
@testable import MacExplorer

private final class DestinationRaceFileManager: FileManager, @unchecked Sendable {
    var failOnMove = 1

    override func moveItem(at srcURL: URL, to dstURL: URL) throws {
        failOnMove -= 1
        if failOnMove != 0 { return try super.moveItem(at: srcURL, to: dstURL) }
        try Data("concurrent writer".utf8).write(to: dstURL)
        throw CocoaError(.fileWriteFileExists)
    }
}

private final class TransferInterleavingManager: FileManager, @unchecked Sendable {
    var afterMove: ((URL, URL) throws -> Void)?

    override func moveItem(at srcURL: URL, to dstURL: URL) throws {
        try super.moveItem(at: srcURL, to: dstURL)
        try afterMove?(srcURL, dstURL)
    }
}

@Suite("FileTransferTask")
struct FileOperationManagerTests {
    @Test("Moving into the same directory through a symlink is a no-op")
    func moveThroughDirectoryAlias() throws {
        try withDirectories { sourceDirectory, destinationDirectory in
            let source = sourceDirectory.appendingPathComponent("file.txt")
            let alias = destinationDirectory.appendingPathComponent("alias")
            try Data("original".utf8).write(to: source)
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: sourceDirectory)
            let result = try FileTransferTask(kind: .move, sources: [source], destinationDirectory: alias).run()
            #expect(result.createdURLs == [source])
            #expect(result.completedMoves.isEmpty)
            #expect(try String(contentsOf: source, encoding: .utf8) == "original")
            #expect(try FileManager.default.contentsOfDirectory(atPath: sourceDirectory.path) == ["file.txt"])
        }
    }

    @Test("A failed atomic move never deletes a concurrently created destination")
    func atomicMoveRacePreservesDestination() throws {
        try withDirectories { sourceDirectory, destinationDirectory in
            let source = sourceDirectory.appendingPathComponent("file.txt")
            try Data("original".utf8).write(to: source)
            let task = FileTransferTask(kind: .move, sources: [source],
                destinationDirectory: destinationDirectory, fileManager: DestinationRaceFileManager())
            #expect(throws: (any Error).self) { try task.run() }
            #expect(try String(contentsOf: source, encoding: .utf8) == "original")
            #expect(try String(contentsOf: destinationDirectory.appendingPathComponent("file.txt"),
                               encoding: .utf8) == "concurrent writer")
        }
    }

    @Test("A symlink destination cannot bypass recursive folder protection")
    func rejectSymlinkIntoSource() throws {
        try withDirectories { source, destination in
            let child = source.appendingPathComponent("child")
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
            let link = destination.appendingPathComponent("link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: child)
            let task = FileTransferTask(kind: .copy, sources: [source], destinationDirectory: link)
            #expect(throws: FileTransferError.self) { try task.run() }
            #expect(try FileManager.default.contentsOfDirectory(atPath: child.path).isEmpty)
        }
    }

    @Test("Skip preserves a dangling destination symlink")
    func skipDanglingLink() throws {
        try withDirectories { sourceDirectory, destinationDirectory in
            let source = sourceDirectory.appendingPathComponent("file.txt")
            let target = destinationDirectory.appendingPathComponent("file.txt")
            try Data("original".utf8).write(to: source)
            try FileManager.default.createSymbolicLink(atPath: target.path, withDestinationPath: "missing")
            let result = try FileTransferTask(kind: .copy, sources: [source],
                destinationDirectory: destinationDirectory, conflictPolicy: .skip).run()
            #expect(result.createdURLs.isEmpty)
            #expect(result.remainingSources == [source])
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: target.path) == "missing")
        }
    }

    private func withDirectories(_ body: (URL, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacExplorerTransferTests-\(UUID().uuidString)", isDirectory: true)
        let source = root.appendingPathComponent("source", isDirectory: true)
        let destination = root.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(source, destination)
    }

    @Test("Copy reports completion and preserves a directory hierarchy")
    func copyWithProgress() throws {
        try withDirectories { sourceDirectory, destinationDirectory in
            let folder = sourceDirectory.appendingPathComponent("Project", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let sourceFile = folder.appendingPathComponent("payload.bin")
            let payload = Data(repeating: 0x5A, count: 1_200_000)
            try payload.write(to: sourceFile)

            let task = FileTransferTask(kind: .copy, sources: [folder], destinationDirectory: destinationDirectory)
            let result = try task.run()
            let results = result.createdURLs

            #expect(results.count == 1)
            #expect(try Data(contentsOf: results[0].appendingPathComponent("payload.bin")) == payload)
            let snapshot = task.snapshot()
            #expect(snapshot.isPrepared)
            #expect(snapshot.completedBytes == snapshot.totalBytes)
            #expect(snapshot.fractionCompleted == 1)
        }
    }

    @Test("Move removes the source and creates the destination")
    func moveWithProgress() throws {
        try withDirectories { sourceDirectory, destinationDirectory in
            let source = sourceDirectory.appendingPathComponent("move-me.txt")
            try Data("move".utf8).write(to: source)

            let task = FileTransferTask(kind: .move, sources: [source], destinationDirectory: destinationDirectory)
            let result = try task.run()
            let results = result.createdURLs

            #expect(!FileManager.default.fileExists(atPath: source.path))
            #expect(results.count == 1)
            #expect(try String(contentsOf: results[0], encoding: .utf8) == "move")
            #expect(result.completedMoves.count == 1)
            #expect(result.completedMoves[0].source == source)
            #expect(result.completedMoves[0].destination == results[0])
            #expect(task.snapshot().fractionCompleted == 1)
        }
    }

    @Test("A completed cut-and-paste move can be undone using its recorded paths")
    func undoCompletedMove() throws {
        try withDirectories { sourceDirectory, destinationDirectory in
            let source = sourceDirectory.appendingPathComponent("cut-me.txt")
            try Data("move".utf8).write(to: source)
            let task = FileTransferTask(kind: .move, sources: [source], destinationDirectory: destinationDirectory)

            let result = try task.run()
            try FileSystemService().undoMoves(result.completedMoves.map {
                (current: $0.destination, original: $0.source)
            })

            #expect(FileManager.default.fileExists(atPath: source.path))
            #expect(!FileManager.default.fileExists(atPath: result.createdURLs[0].path))
            #expect(try String(contentsOf: source, encoding: .utf8) == "move")

            try FileSystemService().undoMoves(result.completedMoves.map {
                (current: $0.source, original: $0.destination)
            })
            #expect(!FileManager.default.fileExists(atPath: source.path))
            #expect(try String(contentsOf: result.createdURLs[0], encoding: .utf8) == "move")
        }
    }

    @Test("Moving and undoing several folders records every destination")
    func undoMultipleMovedFolders() throws {
        try withDirectories { sourceDirectory, destinationDirectory in
            let sources = try (0..<3).map { index -> URL in
                let folder = sourceDirectory.appendingPathComponent("Folder \(index)", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data("\(index)".utf8).write(to: folder.appendingPathComponent("item.txt"))
                return folder
            }
            let task = FileTransferTask(kind: .move, sources: sources, destinationDirectory: destinationDirectory)

            let result = try task.run()
            #expect(result.createdURLs.count == sources.count)
            #expect(result.completedMoves.count == sources.count)
            try FileSystemService().undoMoves(result.completedMoves.map {
                (current: $0.destination, original: $0.source)
            })

            #expect(sources.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
            #expect(result.createdURLs.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        }
    }

    @Test("A cancelled transfer stops before changing files")
    func cancelledTransfer() throws {
        try withDirectories { sourceDirectory, destinationDirectory in
            let source = sourceDirectory.appendingPathComponent("keep.txt")
            try Data("keep".utf8).write(to: source)
            let task = FileTransferTask(kind: .copy, sources: [source], destinationDirectory: destinationDirectory)
            task.cancel()

            #expect(throws: FileTransferError.self) { try task.run() }
            #expect((try? FileManager.default.contentsOfDirectory(atPath: destinationDirectory.path))?.isEmpty == true)
        }
    }

    @Test("A folder cannot be transferred into its own descendant")
    func rejectsDescendantDestination() throws {
        try withDirectories { sourceDirectory, _ in
            let source = sourceDirectory.appendingPathComponent("Parent", isDirectory: true)
            let child = source.appendingPathComponent("Child", isDirectory: true)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            try Data("keep".utf8).write(to: source.appendingPathComponent("keep.txt"))
            let task = FileTransferTask(
                kind: .copy,
                sources: [source],
                destinationDirectory: child
            )

            #expect(throws: FileTransferError.self) { try task.run() }
            #expect(!FileManager.default.fileExists(
                atPath: child.appendingPathComponent("Parent", isDirectory: true).path
            ))
        }
    }

    @Test("Replacing a folder never removes destination-only contents")
    func replacingFolderIsRejectedWithoutDataLoss() throws {
        try withDirectories { sourceDirectory, destinationDirectory in
            let source = sourceDirectory.appendingPathComponent("Project", isDirectory: true)
            let destination = destinationDirectory.appendingPathComponent("Project", isDirectory: true)
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let sourceItem = source.appendingPathComponent("from-source.txt")
            let destinationOnlyItem = destination.appendingPathComponent("destination-only.txt")
            try Data("source".utf8).write(to: sourceItem)
            try Data("destination".utf8).write(to: destinationOnlyItem)

            let task = FileTransferTask(
                kind: .copy,
                sources: [source],
                destinationDirectory: destinationDirectory,
                conflictPolicy: .replace
            )

            #expect(throws: FileTransferError.self) { try task.run() }
            #expect(try String(contentsOf: sourceItem, encoding: .utf8) == "source")
            #expect(try String(contentsOf: destinationOnlyItem, encoding: .utf8) == "destination")
            #expect(!FileManager.default.fileExists(
                atPath: destination.appendingPathComponent("from-source.txt").path
            ))
        }
    }

    @Test("Moving a replacement folder leaves both folder trees untouched")
    func movingReplacementFolderIsRejectedWithoutDataLoss() throws {
        try withDirectories { sourceDirectory, destinationDirectory in
            let source = sourceDirectory.appendingPathComponent("Project", isDirectory: true)
            let destination = destinationDirectory.appendingPathComponent("Project", isDirectory: true)
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let sourceItem = source.appendingPathComponent("from-source.txt")
            let destinationOnlyItem = destination.appendingPathComponent("destination-only.txt")
            try Data("source".utf8).write(to: sourceItem)
            try Data("destination".utf8).write(to: destinationOnlyItem)

            let task = FileTransferTask(
                kind: .move,
                sources: [source],
                destinationDirectory: destinationDirectory,
                conflictPolicy: .replace
            )

            #expect(throws: FileTransferError.self) { try task.run() }
            #expect(try String(contentsOf: sourceItem, encoding: .utf8) == "source")
            #expect(try String(contentsOf: destinationOnlyItem, encoding: .utf8) == "destination")
        }
    }

    @Test("A folder replacement conflict aborts a batch before earlier items change")
    func replacementConflictPreflightsWholeBatch() throws {
        try withDirectories { sourceDirectory, destinationDirectory in
            let firstSource = sourceDirectory.appendingPathComponent("first.txt")
            try Data("first".utf8).write(to: firstSource)
            let sourceFolder = sourceDirectory.appendingPathComponent("Project", isDirectory: true)
            let destinationFolder = destinationDirectory.appendingPathComponent("Project", isDirectory: true)
            try FileManager.default.createDirectory(at: sourceFolder, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
            let destinationOnlyItem = destinationFolder.appendingPathComponent("destination-only.txt")
            try Data("destination".utf8).write(to: destinationOnlyItem)

            let task = FileTransferTask(
                kind: .copy,
                sources: [firstSource, sourceFolder],
                destinationDirectory: destinationDirectory,
                conflictPolicy: .replace
            )

            #expect(throws: FileTransferError.self) { try task.run() }
            #expect(!FileManager.default.fileExists(
                atPath: destinationDirectory.appendingPathComponent("first.txt").path
            ))
            #expect(try String(contentsOf: destinationOnlyItem, encoding: .utf8) == "destination")
        }
    }

    @Test("A paused transfer resumes without losing its work")
    func pausedTransferResumes() throws {
        try withDirectories { sourceDirectory, destinationDirectory in
            let source = sourceDirectory.appendingPathComponent("pause-me.bin")
            let payload = Data(repeating: 0x42, count: 256_000)
            try payload.write(to: source)
            let task = FileTransferTask(kind: .copy, sources: [source], destinationDirectory: destinationDirectory)

            task.pause()
            #expect(task.snapshot().isPaused)
            task.resume()
            #expect(!task.snapshot().isPaused)

            let result = try task.run()
            #expect(try Data(contentsOf: result.createdURLs[0]) == payload)
            #expect(task.snapshot().fractionCompleted == 1)
        }
    }

    @Test("Skipped move sources remain available for another paste")
    func skippedMoveSourcesAreReported() throws {
        try withDirectories { sourceDirectory, destinationDirectory in
            let skipped = sourceDirectory.appendingPathComponent("existing.txt")
            let moved = sourceDirectory.appendingPathComponent("moved.txt")
            try Data("source".utf8).write(to: skipped)
            try Data("move".utf8).write(to: moved)
            try Data("destination".utf8).write(
                to: destinationDirectory.appendingPathComponent("existing.txt")
            )

            let task = FileTransferTask(
                kind: .move,
                sources: [skipped, moved],
                destinationDirectory: destinationDirectory,
                conflictPolicy: .skip
            )
            let result = try task.run()

            #expect(result.remainingSources == [skipped])
            #expect(FileManager.default.fileExists(atPath: skipped.path))
            #expect(!FileManager.default.fileExists(atPath: moved.path))
            #expect(result.completedMoves.map(\.source) == [moved])
        }
    }

    @Test("A transfer failure reports and preserves completed moves")
    func partialMoveFailureIsRecoverable() throws {
        try withDirectories { sourceDirectory, destinationDirectory in
            let folder = sourceDirectory.appendingPathComponent("Folder", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let child = folder.appendingPathComponent("child.txt")
            try Data("payload".utf8).write(to: child)
            let task = FileTransferTask(
                kind: .move,
                // Moving the parent first makes the second original path vanish
                // after preparation, deterministically exercising partial failure.
                sources: [folder, child],
                destinationDirectory: destinationDirectory
            )

            do {
                _ = try task.run()
                Issue.record("Expected a partial transfer failure")
            } catch let failure as FileTransferPartialFailure {
                #expect(failure.partialResult.createdURLs.count == 1)
                #expect(failure.partialResult.completedMoves.count == 1)
                let moves = failure.partialResult.completedMoves.map {
                    (current: $0.destination, original: $0.source)
                }
                try FileSystemService().undoMoves(moves)
                #expect(try String(contentsOf: child, encoding: .utf8) == "payload")
            }
        }
    }

    @Test("Created items keep their contents across undo and redo")
    func createdItemsUndoRedo() throws {
        try withDirectories { _, destinationDirectory in
            let folder = destinationDirectory.appendingPathComponent("Created Folder", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("payload.txt")
            try Data("preserved".utf8).write(to: file)
            let state = CreatedItemsHistoryState(urls: [folder])

            try state.undo()
            #expect(!FileManager.default.fileExists(atPath: folder.path))

            try state.redo()
            #expect(try String(contentsOf: file, encoding: .utf8) == "preserved")

            try state.undo()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            #expect(throws: FileSystemServiceError.self) { try state.redo() }
            try FileManager.default.removeItem(at: folder)
            try state.redo()
            #expect(try String(contentsOf: file, encoding: .utf8) == "preserved")
        }
    }

    @Test("Transfer progress panels do not take focus unless clicked")
    @MainActor
    func progressPanelAvoidsFocusStealing() throws {
        let task = FileTransferTask(
            kind: .copy,
            sources: [URL(fileURLWithPath: "/tmp/source")],
            destinationDirectory: URL(fileURLWithPath: "/tmp")
        )
        let controller = FileOperationProgressWindowController(task: task, parentWindow: nil)
        let panel = try #require(controller.window as? NSPanel)

        #expect(panel.becomesKeyOnlyIfNeeded)
    }

    @Test("An unreadable child fails the whole copy and keeps move sources", arguments: [FileTransferKind.copy, .move])
    func unreadableChild(kind: FileTransferKind) throws {
        try withDirectories { root, destination in
            let fm = FileManager.default
            let tree = root.appendingPathComponent("tree", isDirectory: true)
            try fm.createDirectory(at: tree, withIntermediateDirectories: false)
            let denied = tree.appendingPathComponent("denied")
            let readable = tree.appendingPathComponent("allowed")
            try Data("keep".utf8).write(to: denied)
            try Data("other".utf8).write(to: readable)
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: denied.path)
            defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: denied.path) }
            guard !fm.isReadableFile(atPath: denied.path) else { return }
            let task = FileTransferTask(kind: kind, sources: [tree], destinationDirectory: destination,
                                        sameVolume: { _, _ in false })
            do {
                _ = try task.run()
                Issue.record("An incomplete tree must never count as a successful transfer")
            } catch {
                #expect((error as NSError).code == Int(EACCES))
            }
            #expect(FileSystemService.entryExists(at: denied))
            #expect(FileSystemService.entryExists(at: readable))
            #expect(try fm.contentsOfDirectory(atPath: destination.path).isEmpty)
        }
    }

    @Test("Replacing cannot discard a directory or overwrite a previous batch item")
    func replacementPreflight() throws {
        try withDirectories { root, dest in
            let fm = FileManager.default
            let a = root.appendingPathComponent("report")
            let b = root.appendingPathComponent("other/report")
            try fm.createDirectory(at: b.deletingLastPathComponent(), withIntermediateDirectories: false)
            for file in [a,b] { try Data("source".utf8).write(to: file) }
            let target = dest.appendingPathComponent("report")
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            let child = target.appendingPathComponent("important")
            try Data("child".utf8).write(to: child)
            #expect(throws: FileTransferError.self) {
                try FileTransferTask(kind: .move, sources: [a], destinationDirectory: dest, conflictPolicy: .replace).run()
            }
            #expect(try Data(contentsOf: child) == Data("child".utf8))
            try fm.moveItem(at: target, to: dest.appendingPathComponent("other"))
            try Data("previous".utf8).write(to: target)
            #expect(throws: FileSystemServiceError.self) {
                try FileTransferTask(kind: .move, sources: [a,b], destinationDirectory: dest, conflictPolicy: .replace).run()
            }
            #expect(try Data(contentsOf: target) == Data("previous".utf8))
            #expect([a,b].allSatisfy(FileSystemService.entryExists))
            let approval = TransferConflicts(sources: [a], destination: dest)
            try fm.moveItem(at: target, to: dest.appendingPathComponent("old"))
            try Data("new".utf8).write(to: target)
            #expect(throws: FileSystemServiceError.self) {
                try FileTransferTask(kind: .move, sources: [a], destinationDirectory: dest,
                                     conflictPolicy: .replace, approvedReplacements: approval.existing).run()
            }
            #expect(try Data(contentsOf: target) == Data("new".utf8))
            _ = try FileTransferTask(kind: .move, sources: [a], destinationDirectory: dest, conflictPolicy: .replace).run()
            #expect(try Data(contentsOf: target) == Data("source".utf8))
        }
    }

    @Test("A staged directory with a relative link survives transfer, undo and redo",
          arguments: [FileTransferKind.copy, .move])
    func stagedDirectoryHistory(kind: FileTransferKind) throws {
        try withDirectories { root, destination in
            let manager = FileManager.default
            let source = root.appendingPathComponent("tree", isDirectory: true)
            try manager.createDirectory(at: source, withIntermediateDirectories: false)
            try Data("sample".utf8).write(to: source.appendingPathComponent("data"))
            try manager.createSymbolicLink(atPath: source.appendingPathComponent("link").path, withDestinationPath: "data")
            let result = try FileTransferTask(kind: kind, sources: [source], destinationDirectory: destination,
                                              sameVolume: { _, _ in false }).run()
            let published = try #require(result.createdURLs.first)
            #expect(FileSystemService.entryExists(at: source) == (kind == .copy))
            switch kind {
            case .copy:
                let history = try #require(result.creationHistory)
                try history.undo()
                #expect(!FileSystemService.entryExists(at: published))
                try history.redo()
            case .move:
                let history = MovedItemsHistoryState([(published, source)], recorded: result.moveIdentities)
                try history.apply(undo: true, using: .shared)
                #expect(FileSystemService.entryExists(at: source))
                try history.apply(undo: false, using: .shared)
            }
            let link = published.appendingPathComponent("link")
            #expect(try manager.destinationOfSymbolicLink(atPath: link.path) == "data")
            #expect(try Data(contentsOf: link) == Data("sample".utf8))
            #expect(try manager.contentsOfDirectory(atPath: destination.path) == ["tree"])
        }
    }

    @Test("Snapshots can stop inside a directory walk")
    func cancelSnapshot() throws {
        try withDirectories { root, _ in
            try Data().write(to: root.appendingPathComponent("child"))
            var visits = 0
            #expect(throws: CancellationError.self) {
                _ = try CreationSnapshot(at: root) {
                    visits += 1
                    if visits == 2 { throw CancellationError() }
                }
            }
            #expect(visits == 2)
        }
    }

    @Test("A race publishing the last copy leaves earlier copies undoable")
    func partialCopyHistory() throws {
        try withDirectories { root, destination in
            let files = ["first", "last"].map { root.appendingPathComponent($0) }
            for file in files { try Data("source".utf8).write(to: file) }
            let manager = DestinationRaceFileManager()
            manager.failOnMove = 2
            let transfer = FileTransferTask(kind: .copy, sources: files, destinationDirectory: destination,
                                            fileManager: manager)
            do {
                _ = try transfer.run()
                Issue.record("Expected a conflict publishing the second item")
            } catch let failure as FileTransferPartialFailure {
                let history = try #require(failure.partialResult.creationHistory)
                #expect(failure.partialResult.remainingSources == [files[1]])
                try history.undo()
                #expect(!FileSystemService.entryExists(at: destination.appendingPathComponent("first")))
                #expect(try Data(contentsOf: destination.appendingPathComponent("last")) == Data("concurrent writer".utf8))
                try history.redo()
                #expect(try Data(contentsOf: destination.appendingPathComponent("first")) == Data("source".utf8))
            }
        }
    }

    @Test("A save during publication is retained on both sides of a cross-volume move",
          arguments: [true, false])
    func saveDuringMovePublication(atomic: Bool) throws {
        try withDirectories { root, destination in
            let manager = TransferInterleavingManager()
            let source = root.appendingPathComponent("note.txt")
            let output = destination.appendingPathComponent("note.txt")
            try Data("first".utf8).write(to: source)
            manager.afterMove = { _, target in
                if target.path == output.path {
                    try Data("latest saved".utf8).write(to: source, options: atomic ? .atomic : [])
                }
            }
            let task = FileTransferTask(kind: .move, sources: [source], destinationDirectory: destination,
                                        fileManager: manager, sameVolume: { _, _ in false })
            #expect(throws: FileRecoveryError.self) { try task.run() }
            #expect(try Data(contentsOf: source) == Data("latest saved".utf8))
            #expect(try Data(contentsOf: output) == Data("first".utf8))
            #expect(try manager.contentsOfDirectory(atPath: root.path) == ["note.txt"])
        }
    }

    @Test("A file created after the source is claimed is never deleted")
    func recreatedMoveSource() throws {
        try withDirectories { root, destination in
            let manager = TransferInterleavingManager()
            let source = root.appendingPathComponent("note.txt")
            try Data("first".utf8).write(to: source)
            manager.afterMove = { old, _ in
                if old.path == source.path { try Data("new".utf8).write(to: source, options: .withoutOverwriting) }
            }
            _ = try FileTransferTask(kind: .move, sources: [source], destinationDirectory: destination,
                                     fileManager: manager, sameVolume: { _, _ in false }).run()
            #expect(try Data(contentsOf: source) == Data("new".utf8))
            #expect(try Data(contentsOf: destination.appendingPathComponent("note.txt")) == Data("first".utf8))
        }
    }

    @Test("Overwriting requires the revision approved before queuing")
    func changedReplacementRevision() throws {
        try withDirectories { root, destination in
            let file = root.appendingPathComponent("data")
            let target = destination.appendingPathComponent("data")
            try Data("incoming".utf8).write(to: file)
            try Data("old".utf8).write(to: target)
            let approval = TransferConflicts(sources: [file], destination: destination)
            let identity = FileEntryIdentity(at: target)
            try Data("new edit".utf8).write(to: target)
            #expect(FileEntryIdentity(at: target) == identity)
            let task = FileTransferTask(kind: .move, sources: [file], destinationDirectory: destination,
                                        conflictPolicy: .replace, approvedReplacements: approval.existing)
            #expect(throws: FileSystemServiceError.self) { try task.run() }
            #expect(try Data(contentsOf: target) == Data("new edit".utf8))
            #expect(FileSystemService.entryExists(at: file))
        }
    }

    @Test("Late writes to a replacement backup are preserved for recovery")
    func changedBackup() throws {
        try withDirectories { root, destination in
            let manager = TransferInterleavingManager()
            let file = root.appendingPathComponent("data")
            let target = destination.appendingPathComponent("data")
            try Data("incoming".utf8).write(to: file)
            try Data("old".utf8).write(to: target)
            var backup: URL?
            manager.afterMove = { old, new in
                if old.path == target.path { backup = new }
                if new.path == target.path, let backup { try Data("late edit".utf8).write(to: backup) }
            }
            let task = FileTransferTask(kind: .copy, sources: [file], destinationDirectory: destination,
                                        conflictPolicy: .replace, fileManager: manager)
            #expect(throws: FileRecoveryError.self) { try task.run() }
            #expect(try Data(contentsOf: #require(backup)) == Data("late edit".utf8))
            #expect(try Data(contentsOf: target) == Data("incoming".utf8))
        }
    }

    @Test("Keep Both remembers suffixes but still checks new external entries")
    func numberedCopyBatch() throws {
        try withDirectories { root, destination in
            let manager = TransferInterleavingManager()
            let count = ProcessInfo.processInfo.environment["MAC_EXPLORER_COPY_BENCHMARK"] == nil ? 12 : 400
            let files = try (0..<count).map { index in
                let directory = root.appendingPathComponent(String(index), isDirectory: true)
                try manager.createDirectory(at: directory, withIntermediateDirectories: false)
                let file = directory.appendingPathComponent("shared.txt")
                try Data().write(to: file)
                return file
            }
            let external = destination.appendingPathComponent("shared 3.txt")
            manager.afterMove = { _, target in
                if target.lastPathComponent == "shared 2.txt" {
                    try Data("external".utf8).write(to: external, options: .withoutOverwriting)
                }
            }
            let start = ProcessInfo.processInfo.systemUptime
            let result = try FileTransferTask(kind: .copy, sources: files, destinationDirectory: destination,
                                              conflictPolicy: .keepBoth, fileManager: manager).run()
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            if count == 400 { print("COPY_BENCH count=\(count) seconds=\(elapsed)") }
            let names = ["shared.txt", "shared 2.txt"] + (4...(count + 1)).map { "shared \($0).txt" }
            #expect(result.createdURLs.map(\.lastPathComponent) == names)
            #expect(try Data(contentsOf: external) == Data("external".utf8))
        }
    }

    @Test("Long duplicate names leave room for the extension and growing suffix")
    func longKeepBoth() throws {
        try withDirectories { root, _ in
            let source = root.appendingPathComponent(String(repeating: "n", count: 250) + ".txt")
            try Data("payload".utf8).write(to: source)
            let task = FileTransferTask(kind: .copy, sources: Array(repeating: source, count: 10),
                                        destinationDirectory: root, conflictPolicy: .keepBoth)
            let result = try task.run()
            #expect(Set(result.createdURLs).count == 10)
            for (index, url) in result.createdURLs.enumerated() {
                #expect(url.lastPathComponent.utf8.count <= 255)
                #expect(url.lastPathComponent.hasSuffix(" \(index + 2).txt"))
                #expect(try Data(contentsOf: url) == Data("payload".utf8))
            }
            let history = try #require(result.creationHistory)
            try history.undo()
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [source.lastPathComponent])
            try history.redo()
        }
    }

    @Test("Generated names respect complex graphemes and compound extensions")
    func unicodeNumbering() {
        let name = GeneratedFilename(in: FileManager.default.temporaryDirectory)
        let cluster = "한👩🏽‍💻"
        let stem = String(repeating: cluster, count: 50)
        let result = name.make(stem: stem, suffix: " 28", fileExtension: ".tar.gz")
        #expect(result.utf8.count <= name.limit)
        #expect(result.hasSuffix(" 28.tar.gz"))
        #expect(stem.hasPrefix(String(result.dropLast(" 28.tar.gz".count))))
    }
}

extension FileOperationManagerTests {
    @Test("Conflict preview pairs matching revisions and excludes fresh filenames")
    func conflictPreview() throws {
        try withDirectories { source, destination in
            let file = source.appendingPathComponent("report.txt")
            try Data([1, 2]).write(to: file)
            let target = destination.appendingPathComponent("report.txt")
            try Data([3]).write(to: target)
            let conflicts = TransferConflicts(sources: [file, source.appendingPathComponent("new")],
                                              destination: destination, includePreview: true)
            #expect(conflicts.pairs.count == 1)
            let pair = try #require(conflicts.pairs.first)
            #expect(pair.source == file && pair.target == target)
            #expect(pair.incoming?.byteCount == 2)
            #expect(pair.existing.byteCount == 1)
            #expect(conflicts.existing[target.path] == pair.existing)
            #expect(conflicts.allowsReplacement)
        }
    }
}

extension FileOperationManagerTests {
    @Test func transferOutcome() throws {
        let sources = ["a", "b", "c"].map { URL(fileURLWithPath: "/" + $0) }
        let remaining = Array(sources.dropFirst())
        let partial = FileTransferResult(createdURLs: [sources[0]], completedMoves: [], remainingSources: remaining)
        for reason in [TransferSummary.Reason.cancelled, .skipped, .failed] {
            let result = try #require(TransferSummary(kind: .copy, sources: sources, result: partial, reason: reason))
            #expect(result.completed == 1 && result.remaining == remaining)
        }
        let cancelled = try #require(TransferSummary(kind: .move, sources: sources, result: nil, reason: .cancelled))
        #expect(cancelled.completed == 0 && cancelled.remaining == sources)
        let complete = FileTransferResult(createdURLs: sources, completedMoves: [])
        #expect(TransferSummary(kind: .copy, sources: sources, result: complete, reason: .skipped) == nil)
        #expect(TransferSummary(kind: .move, sources: sources, result: partial, reason: .skipped)?.completed == 0)
    }
}
