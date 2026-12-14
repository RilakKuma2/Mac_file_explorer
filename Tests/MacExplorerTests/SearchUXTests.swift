import AppKit
import Testing
@testable import MacExplorer

@MainActor
@Suite(.serialized)
struct SearchUXTests {
    func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(descendants) }
    func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try #require(condition())
    }

    func search(_ query: String, in browser: MainViewController) throws {
        let field = try #require(descendants(browser.view).compactMap { $0 as? NSSearchField }.first)
        field.stringValue = query
        browser.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
    }

    @Test func similarNamesAndHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for city in ["Seoul", "Busan"] {
            let dir = root.appendingPathComponent(city + "/draft", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data().write(to: dir.appendingPathComponent("report.txt"))
        }
        let browser = MainViewController(initialURL: root)
        let window = NSWindow(contentViewController: browser)
        defer { window.contentViewController = nil }
        let list = try #require(browser.children.compactMap { $0 as? FileListViewController }.first)
        try await wait { list.allItems.count == 2 }
        try search("report", in: browser)
        try await wait { list.showsResultLocations && list.visibleItems.count == 2 }
        #expect(Set(list.visibleItems.map { list.resultLocation(for: $0) }) == ["Seoul/draft", "Busan/draft"])
        let file = try #require(list.visibleItems.first?.url)
        list.select(url: file)
        browser.openContainingFolder(nil)
        try await wait { !list.showsResultLocations && list.selectedItems.first?.url == file }
        #expect(browser.currentURL.standardizedFileURL.path == file.deletingLastPathComponent().standardizedFileURL.path)
        browser.goBack(nil)
        try await wait { list.showsResultLocations && list.selectedItems.first?.url == file }
    }
}

extension SearchUXTests {
    @Test func narrowQueryRemainsVisible() throws {
        let browser = MainViewController(initialLocation: .home)
        let window = NSWindow(contentViewController: browser)
        defer { window.contentViewController = nil }
        let field = try #require(descendants(browser.view).compactMap { $0 as? NSSearchField }.first)
        let address = try #require(descendants(browser.view).compactMap { $0 as? BreadcrumbBarView }.first)
        try search("project", in: browser)
        browser.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))
        for width: CGFloat in [520, 519, 320, 740] {
            window.setContentSize(.init(width: width, height: 480))
            browser.view.frame.size = NSSize(width: width, height: 480)
            browser.viewDidLayout()
            browser.view.layoutSubtreeIfNeeded()
            #expect(!field.isHidden && field.stringValue == "project")
            if width < 520 {
                #expect(field.frame.width > width - 30)
                #expect(!address.convert(address.bounds, to: nil).intersects(field.convert(field.bounds, to: nil)))
            }
        }
    }
}

extension SearchUXTests {
    @Test func clearOnlyKindFilter() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["notes.txt", "other.md"] { try Data().write(to: folder.appendingPathComponent(name)) }
        let browser = MainViewController(initialURL: folder)
        let window = NSWindow(contentViewController: browser)
        defer { window.contentViewController = nil }
        let list = try #require(browser.children.compactMap { $0 as? FileListViewController }.first)
        try await wait { list.visibleItems.count == 2 }
        list.setKindFilter(.images)
        try search("notes", in: browser)
        try await wait { list.allItems.count == 1 && list.visibleItems.isEmpty }
        let button = try #require(descendants(browser.view).compactMap { $0 as? NSButton }
            .first { $0.identifier?.rawValue == "clearKindFilter" })
        #expect(!button.isHiddenOrHasHiddenAncestor && button.title.contains(FileFilterKind.images.title))
        button.performClick(nil)
        try await wait { list.visibleItems.count == 1 }
        #expect(list.visibleItems.first?.name == "notes.txt")
        #expect(list.currentKindFilter == .all)
    }
}

extension SearchUXTests {
    @Test func officeDocumentFilter() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let docs = ["회의록.hwpx", "보고서.HWP", "발표.PpTx", "계약서.pdf", "일정.xlsx", "제안서.docx", "old.ppt"]
        for name in docs + ["image.png"] { try Data().write(to: root.appendingPathComponent(name)) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("folder.hwp"), withIntermediateDirectories: true)
        let items = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).map {
            FileItem(url: $0, resourceValues: try $0.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]))
        }
        let query = FileListQuery(filterText: "", kindFilter: .documents, sort: FileSortDescriptor())
        #expect(Set(query.evaluate(items).map { $0.url.lastPathComponent }) == Set(docs))
    }
}

extension SearchUXTests {
    @Test(arguments: [FileViewMode.details, .icons])
    func clearRestoresBrowsingPosition(mode: FileViewMode) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0..<100 { try Data().write(to: root.appendingPathComponent("File-\(index).txt")) }
        let browser = MainViewController(initialURL: root)
        let window = NSWindow(contentViewController: browser)
        window.setContentSize(.init(width: 850, height: 510))
        defer { window.contentViewController = nil }
        let list = try #require(browser.children.compactMap { $0 as? FileListViewController }.first)
        try await wait { list.visibleItems.count == 100 }
        list.setDateGroupingMode(.disabled)
        list.setViewMode(mode)
        browser.view.layoutSubtreeIfNeeded()
        let chosen = list.visibleItems[72].url
        list.select(url: chosen)
        browser.view.layoutSubtreeIfNeeded()
        let previous = list.browsingPosition()
        #expect(previous.origin.y > 0)
        try search("File-", in: browser)
        try search("File-9", in: browser)
        try await wait { list.showsResultLocations && !list.visibleItems.isEmpty }
        try search("", in: browser)
        try await wait { !list.showsResultLocations && list.visibleItems.count == 100 }
        #expect(list.selectedItems.map(\.url) == [chosen])
        #expect(abs(list.browsingPosition().origin.y - previous.origin.y) < 2)
    }
}
