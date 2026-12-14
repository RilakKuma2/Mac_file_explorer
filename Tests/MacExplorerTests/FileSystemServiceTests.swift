import Foundation
import Testing
@testable import MacExplorer

@Suite("FileSystemService")
struct FileSystemServiceTests {
    @Test("Dangling symlinks participate in naming and move undo")
    func danglingLinkUndo() throws {
        try withTemporaryDirectory { directory in
            let original = directory.appendingPathComponent("link")
            let moved = directory.appendingPathComponent("moved")
            try FileManager.default.createSymbolicLink(atPath: original.path, withDestinationPath: "missing")
            let service = FileSystemService()
            #expect(service.uniqueDestination(named: "link", in: directory, preservingExtension: false) != original)
            try FileManager.default.moveItem(at: original, to: moved)
            try service.undoMoves([(current: moved, original: original)])
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: original.path) == "missing")
            try service.undoCreatedItems([original])
            #expect(!FileSystemService.entryExists(at: original))
        }
    }

    private let service = FileSystemService()

    private func withTemporaryDirectory(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacExplorerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory)
    }

    @Test("Batched listing preserves file and folder display names")
    func listingPreservesDisplayNames() throws {
        try withTemporaryDirectory { directory in
            try Data().write(to: directory.appendingPathComponent("한글 document.txt"))
            try FileManager.default.createDirectory(
                at: directory.appendingPathComponent("Folder with spaces"),
                withIntermediateDirectories: false
            )
            let items = try service.contents(of: directory, showHidden: true)
            #expect(items.count == 2)
            for item in items {
                #expect(item.name == FileManager.default.displayName(atPath: item.url.path))
            }
        }
    }

    @Test("Creating folders avoids name collisions")
    func createFolderChoosesUniqueName() throws {
        try withTemporaryDirectory { directory in
            let first = try service.createFolder(in: directory, preferredName: "Folder")
            let second = try service.createFolder(in: directory, preferredName: "Folder")

            #expect(first.lastPathComponent == "Folder")
            #expect(second.lastPathComponent == "Folder 2")
            #expect(FileManager.default.fileExists(atPath: first.path))
            #expect(FileManager.default.fileExists(atPath: second.path))
        }
    }

    @Test("Creating text documents avoids name collisions")
    func createTextDocumentChoosesUniqueName() throws {
        try withTemporaryDirectory { directory in
            let first = try service.createEmptyFile(in: directory, preferredName: "Notes.txt")
            let second = try service.createEmptyFile(in: directory, preferredName: "Notes.txt")

            #expect(first.lastPathComponent == "Notes.txt")
            #expect(second.lastPathComponent == "Notes 2.txt")
            #expect((try Data(contentsOf: first)).isEmpty)
            #expect((try Data(contentsOf: second)).isEmpty)
        }
    }

    @Test("Rename rejects path separators")
    func renameRejectsPathSeparators() throws {
        try withTemporaryDirectory { directory in
            let source = directory.appendingPathComponent("Original")
            try Data().write(to: source)

            #expect(throws: (any Error).self) {
                try service.rename(source, to: "nested/name")
            }
            #expect(FileManager.default.fileExists(atPath: source.path))
        }
    }

    @Test("Duplicate preserves the filename extension")
    func duplicatePreservesExtension() throws {
        try withTemporaryDirectory { directory in
            let source = directory.appendingPathComponent("notes.txt")
            try Data("hello".utf8).write(to: source)

            let duplicate = try service.duplicate(source)

            #expect(duplicate.lastPathComponent == "notes copy.txt")
            #expect(try String(contentsOf: duplicate, encoding: .utf8) == "hello")
        }
    }

    @Test("Copy does not overwrite an existing file")
    func copyAvoidsOverwritingExistingFile() throws {
        try withTemporaryDirectory { directory in
            let sourceDirectory = directory.appendingPathComponent("source", isDirectory: true)
            let destinationDirectory = directory.appendingPathComponent("destination", isDirectory: true)
            try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

            let source = sourceDirectory.appendingPathComponent("report.txt")
            try Data("new".utf8).write(to: source)
            try Data("old".utf8).write(to: destinationDirectory.appendingPathComponent("report.txt"))

            try service.copy([source], to: destinationDirectory)

            #expect(
                try String(contentsOf: destinationDirectory.appendingPathComponent("report 2.txt"), encoding: .utf8) == "new"
            )
        }
    }

    @Test("Moving inside the same folder is a no-op")
    func moveWithinSameFolderDoesNotRenameItem() throws {
        try withTemporaryDirectory { directory in
            let source = directory.appendingPathComponent("stay.txt")
            try Data("content".utf8).write(to: source)

            try service.move([source], to: directory)

            #expect(FileManager.default.fileExists(atPath: source.path))
            #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("stay 2.txt").path))
        }
    }

    @Test("A direct listing inherits the directory volume locality")
    func directListingUsesDirectoryVolumeLocality() throws {
        try withTemporaryDirectory { directory in
            try Data("content".utf8).write(to: directory.appendingPathComponent("item.txt"))
            let locality = try directory.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal
            let expected = try #require(locality as Bool?)

            let items = try service.contents(of: directory, showHidden: true)

            #expect(items.count == 1)
            #expect(items[0].isOnLocalVolume == expected)
        }
    }

    @Test("Undo helpers remove created items and restore moves")
    func undoFileOperations() throws {
        try withTemporaryDirectory { directory in
            let originalDirectory = directory.appendingPathComponent("original", isDirectory: true)
            let destinationDirectory = directory.appendingPathComponent("destination", isDirectory: true)
            try FileManager.default.createDirectory(at: originalDirectory, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

            let original = originalDirectory.appendingPathComponent("notes.txt")
            let moved = destinationDirectory.appendingPathComponent("notes.txt")
            try Data("hello".utf8).write(to: original)
            try FileManager.default.moveItem(at: original, to: moved)
            try service.undoMoves([(current: moved, original: original)])
            #expect(FileManager.default.fileExists(atPath: original.path))
            #expect(!FileManager.default.fileExists(atPath: moved.path))

            let created = try service.duplicate(original)
            try service.undoCreatedItems([created])
            #expect(!FileManager.default.fileExists(atPath: created.path))
        }
    }

    @Test("Search includes matching items in child folders")
    func recursiveSearchFindsNestedItems() throws {
        try withTemporaryDirectory { directory in
            let child = directory.appendingPathComponent("child", isDirectory: true)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            try Data("nested".utf8).write(to: child.appendingPathComponent("quarterly report.txt"))
            try Data("other".utf8).write(to: directory.appendingPathComponent("notes.txt"))

            let results = service.search(in: directory, query: "report", showHidden: false)

            #expect(results.map(\.url.lastPathComponent) == ["quarterly report.txt"])
        }
    }

    @Test("Search terms match names below the root, not the root's own location")
    func recursiveSearchIgnoresRootLocation() throws {
        try withTemporaryDirectory { directory in
            let root = directory.appendingPathComponent("archive-root", isDirectory: true)
            let nested = root.appendingPathComponent("archive-2024", isDirectory: true)
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            try Data().write(to: root.appendingPathComponent("notes.txt"))
            try Data().write(to: nested.appendingPathComponent("photo.jpg"))
            try Data().write(to: nested.appendingPathComponent("photo.png"))

            // "archive" is in the root's own name; only the nested folder and
            // what it contains mention it below the root.
            let names = Set(service.search(in: root, query: "archive", showHidden: false).map(\.url.lastPathComponent))
            #expect(names == ["archive-2024", "photo.jpg", "photo.png"])
            let byExtension = service.search(in: root, query: "ext:jpg", showHidden: false)
            #expect(byExtension.map(\.url.lastPathComponent) == ["photo.jpg"])
        }
    }

    @Test("Recursive search stops promptly when cancelled")
    func recursiveSearchCancellation() throws {
        try withTemporaryDirectory { directory in
            for index in 0..<100 {
                try Data().write(to: directory.appendingPathComponent("item-\(index).txt"))
            }
            var continuationChecks = 0

            let results = service.search(
                in: directory,
                query: "item",
                showHidden: false,
                shouldContinue: {
                    continuationChecks += 1
                    return continuationChecks < 5
                }
            )

            #expect(continuationChecks == 5)
            #expect(results.count < 100)
        }
    }

    @Test("Unsafe size filters cannot trap or overflow after scaling")
    func sizeFilters() throws {
        try withTemporaryDirectory { root in
            try Data(repeating: 0, count: 1600).write(to: root.appendingPathComponent("test"))
            for input in ["1e30", "NaN", "inf", "-1", "9223372036854775808", "100000000TB"] {
                #expect(service.search(in: root, query: "size:>" + input, showHidden: true).isEmpty)
            }
            #expect(service.search(in: root, query: "size:>1.5KB", showHidden: true).count == 1)
        }
    }

    @Test("Folder comparisons check contents, normalize aliases and report missing roots")
    func compareContents() throws {
        try withTemporaryDirectory { root in
            let fm = FileManager.default
            let left = root.appendingPathComponent("left")
            let right = root.appendingPathComponent("right")
            try fm.createDirectory(at: left, withIntermediateDirectories: false)
            let missing = FolderComparisonService.compare(left: left, right: right)
            #expect(missing.unreadableCount > 0)
            #expect(!missing.text.contains(L10n.text("The folder contents match.")))
            try fm.createDirectory(at: right, withIntermediateDirectories: false)
            for (folder, text) in [(left, "AAA"), (right, "BBB")] {
                let file = folder.appendingPathComponent("note")
                try Data(text.utf8).write(to: file)
                try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1700000000)], ofItemAtPath: file.path)
                try Data("match".utf8).write(to: folder.appendingPathComponent("equal"))
            }
            let report = FolderComparisonService.compare(left: left.resolvingSymlinksInPath(), right: right)
            #expect(report.different == ["note"])
            #expect(report.identicalCount == 1)
            #expect(report.unreadableCount == 0)
        }
    }

    @Test("Scans mark truncated results and avoid counting hard links twice")
    func partialScans() throws {
        try withTemporaryDirectory { root in
            let first = root.appendingPathComponent("test1")
            try Data("payload".utf8).write(to: first)
            try FileManager.default.linkItem(at: first, to: root.appendingPathComponent("test2"))
            #expect(DuplicateFinderService.find(in: root, showHidden: true).groups.isEmpty)
            #expect(DuplicateFinderService.find(in: root, showHidden: true, limit: 1).incomplete)
            let report = service.searchReport(in: root, query: "test", showHidden: true, limit: 1)
            #expect(report.items.count == 1)
            #expect(report.incomplete)
        }
    }

    @Test("A case-only rename can be undone, redone and included in a batch")
    func caseOnlyRenameHistory() throws {
        try withTemporaryDirectory { directory in
            let manager = FileManager.default
            let service = FileSystemService()
            let source = directory.appendingPathComponent("readme.txt")
            try Data("note".utf8).write(to: source)
            let renamed = try service.rename(source, to: "README.txt")
            let history = MovedItemsHistoryState([(renamed, source)])
            try history.apply(undo: true, using: service)
            #expect(try manager.contentsOfDirectory(atPath: directory.path) == ["readme.txt"])
            try history.apply(undo: false, using: service)
            #expect(try manager.contentsOfDirectory(atPath: directory.path) == ["README.txt"])
            _ = try service.batchRename([(renamed, "Readme.txt")])
            #expect(try manager.contentsOfDirectory(atPath: directory.path) == ["Readme.txt"])
        }
    }

    @Test("A distinct hard link is still a name collision")
    func hardLinkCollision() throws {
        try withTemporaryDirectory { directory in
            let source = directory.appendingPathComponent("file")
            let other = directory.appendingPathComponent("alias")
            try Data("note".utf8).write(to: source)
            try FileManager.default.linkItem(at: source, to: other)
            #expect(throws: FileSystemServiceError.self) {
                try FileSystemService.shared.batchRename([(source, "alias")])
            }
            #expect(FileSystemService.entryExists(at: source))
            #expect(FileSystemService.entryExists(at: other))
        }
    }

    @Test("The Images filter and kind:image search agree, including TIFF, BMP and named directories")
    func consistentImageFilters() throws {
        try withTemporaryDirectory { root in
            let files = ["sample.bmp", "sample.tif", "sample.jpeg", "sample.txt"]
            for name in files { try Data().write(to: root.appendingPathComponent(name)) }
            try FileManager.default.createDirectory(at: root.appendingPathComponent("folder.png"),
                                                    withIntermediateDirectories: false)
            let service = FileSystemService()
            let items = try service.contents(of: root, showHidden: true)
            let query = FileListQuery(filterText: "", kindFilter: .images, sort: FileSortDescriptor())
            let filtered = Set(query.evaluate(items).map(\.name))
            let found = service.search(in: root, query: "kind:image", showHidden: true)
            #expect(filtered == Set(files.prefix(3)))
            #expect(filtered == Set(found.map(\.name)))
        }
    }

    @Test("Invalid filters fail the whole query instead of silently returning a broader result")
    func invalidSearchTokens() throws {
        try withTemporaryDirectory { root in
            try Data("abc".utf8).write(to: root.appendingPathComponent("sample.txt"))
            for token in ["size:>1e30", "size:>NaN", "size:2KB", "modified:2024-02-31",
                          "date:tomorrow", "tag:", "kind:", "ext:txt,,pdf", "ext:."] {
                let report = service.searchReport(in: root, query: "sample \(token) size:>0", showHidden: true)
                #expect(report.invalidFilter == token)
                #expect(report.items.isEmpty)
            }
            let valid = service.searchReport(in: root, query: "sample size:>0 date:2020-01-01", showHidden: true)
            #expect(valid.items.count == 1)
            #expect(valid.invalidFilter == nil)
        }
    }
}
