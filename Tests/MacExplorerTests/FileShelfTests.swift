import AppKit
import Testing
@testable import MacExplorer

@MainActor
struct FileShelfTests {
    @Test("Disconnected entries persist, remain removable and rejoin later transfers")
    func reconnect() throws {
        let suite = "FileShelfTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let volume = root.appendingPathComponent("volume", isDirectory: true)
        let disconnected = root.appendingPathComponent("offline", isDirectory: true)
        try manager.createDirectory(at: volume, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let file = volume.appendingPathComponent("file")
        let local = root.appendingPathComponent("local")
        for url in [file, local] { try Data().write(to: url) }
        let shelf = FileShelf(defaults: defaults)
        shelf.add([file, local, file])
        try manager.moveItem(at: volume, to: disconnected)
        let offline = FileShelf(defaults: defaults)
        #expect(offline.urls == [file, local])
        #expect(FileShelf.availableItems(in: offline.urls) == [local])
        offline.remove([local])
        try manager.moveItem(at: disconnected, to: volume)
        let restored = FileShelf(defaults: defaults)
        #expect(FileShelf.availableItems(in: restored.urls) == [file])
        try manager.moveItem(at: volume, to: disconnected)
        restored.remove(at: IndexSet(integer: 0))
        #expect(FileShelf(defaults: defaults).urls.isEmpty)
    }
}

extension FileShelfTests {
    @Test("Shelf selection never expands to other files when entries are unavailable")
    func transferSelection() {
        let urls = ["A", "B", "C"].map { URL(fileURLWithPath: "/" + $0) }
        let online: Set<URL> = [urls[0], urls[2]]
        #expect(FileShelf.transferItems(urls, selection: [], available: online) == [urls[0], urls[2]])
        #expect(FileShelf.transferItems(urls, selection: [2], available: online) == [urls[2]])
        #expect(FileShelf.transferItems(urls, selection: [0, 1], available: online) == [urls[0]])
        #expect(FileShelf.transferItems(urls, selection: [1, 5], available: online).isEmpty)
        #expect(FileShelf.transferItems(urls, selection: [0], available: []).isEmpty)
    }
}

extension FileShelfTests {
    @Test("Destination follows tab changes and respects an explicit pin")
    func target() throws {
        let first = FileManager.default.temporaryDirectory
        let second = first.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: second) }
        let container = ExplorerWindowViewController(initialURL: first)
        let window = NSWindow(contentViewController: container)
        defer { window.contentViewController = nil }
        let panel = FileShelfWindowController()
        panel.follow(container.currentBrowser)
        #expect(panel.destination?.path == first.path)
        container.addTab(at: second)
        #expect(panel.destination?.path == second.path)
        let box = NSButton()
        box.state = .on
        panel.pinChanged(box)
        container.closeCurrentTab()
        #expect(panel.destination?.path == second.path)
        box.state = .off
        panel.pinChanged(box)
        #expect(panel.destination?.path == first.path)
        container.currentBrowser?.goHome(nil)
        #expect(panel.destination == nil)
    }
}
