import AppKit
import Testing
@testable import MacExplorer

struct DirectoryPerformanceTests {
    @Test("Superseded directory enumeration can cancel before reading metadata")
    func cancelledListing() {
        #expect(throws: CancellationError.self) {
            try FileSystemService.shared.contents(of: FileManager.default.temporaryDirectory,
                showHidden: true, shouldContinue: { false })
        }
    }

    @Test("Opt-in directory listing and presentation benchmark")
    @MainActor
    func directoryBenchmark() throws {
        guard let path = ProcessInfo.processInfo.environment["MAC_EXPLORER_BENCHMARK_DIRECTORY"] else { return }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isHiddenKey,
            .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey,
            .localizedTypeDescriptionKey, .contentTypeKey]
        let controller = FileListViewController()
        _ = controller.view
        for pass in 0..<3 {
            let start = Date()
            let oldURLs = try FileManager.default.contentsOfDirectory(at: url,
                includingPropertiesForKeys: Array(keys), options: [])
            let oldItems = oldURLs.compactMap { child -> FileItem? in
                guard let values = try? child.resourceValues(forKeys: keys) else { return nil }
                return FileItem(url: child, resourceValues: values)
            }
            let oldEnd = Date()
            let items = try FileSystemService.shared.contents(of: url, showHidden: true)
            let listEnd = Date()
            controller.display(items: items, in: url)
            let renderEnd = Date()
            print("DIRECTORY_BENCH pass=\(pass) count=\(oldItems.count)/\(items.count) initialListing=\(oldEnd.timeIntervalSince(start)) currentListing=\(listEnd.timeIntervalSince(oldEnd)) presentation=\(renderEnd.timeIntervalSince(listEnd))")
        }
    }

    @Test("Deferred types match full metadata without changing snapshot identity")
    func lazyTypes() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["z.txt", "img.png", "a.txt"] {
            try Data().write(to: folder.appendingPathComponent(name))
        }
        let service = FileSystemService()
        let items = try service.contents(of: folder, showHidden: true)
        let before = Set(items)
        for item in items {
            let full = try #require(service.item(for: item.url))
            #expect(item.kind == full.kind)
            #expect(item.contentType == full.contentType)
        }
        #expect(before == Set(items))
        let sort = FileSortDescriptor(key: .kind, ascending: false)
        let prepared = try service.prepare(folder, showHidden: true, sort: sort, shouldContinue: { true })
        #expect(prepared.items.map(\.name) == sort.sort(items).map(\.name))
    }
}
