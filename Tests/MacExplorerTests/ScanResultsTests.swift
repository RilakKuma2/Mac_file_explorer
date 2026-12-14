import AppKit
import Testing
@testable import MacExplorer

@MainActor
struct ScanResultsTests {
    @Test func bothSidesAndCompleteCopy() {
        let left = URL(fileURLWithPath: "/L")
        let right = URL(fileURLWithPath: "/R")
        let report = FolderComparisonReport(leftOnly: (1...2001).map { "file-\($0)" }, rightOnly: ["notes"],
                                            different: ["sub/data"], identicalCount: 0, unreadableCount: 1)
        let results = ScanResults(report, left: left, right: right)
        #expect(results.rows.count == 2004)
        #expect(results.rows.suffix(3).map(\.url.path) == ["/R/notes", "/L/sub/data", "/R/sub/data"])
        #expect(results.fullText().contains("file-2001"))
        #expect(results.summary.contains(L10n.text("Incomplete comparison")))
    }

    @Test func stoppedScanNeverPresents() async throws {
        let progress = ScanProgressView()
        var presented = false
        let root = FileManager.default.temporaryDirectory
        progress.run(title: "Scan", work: {
            ScanResults(DuplicateFinderReport(groups: [], scannedFileCount: 0, incomplete: true), root: root)
        }, completion: { _ in presented = true })
        #expect(!progress.isHidden)
        progress.stop()
        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(!presented && progress.isHidden)
    }

    @Test func duplicateRowsAndMissingFile() async throws {
        let root = FileManager.default.temporaryDirectory
        let files = [UUID(), UUID()].map { root.appendingPathComponent($0.uuidString) }
        let results = ScanResults(DuplicateFinderReport(groups: [.init(digest: "abc", size: 3, urls: files)],
                                                       scannedFileCount: 2, incomplete: true), root: root)
        #expect(results.rows.map(\.url) == files)
        #expect(results.fullText().contains("abc"))
        #expect(results.summary.contains(L10n.text("Incomplete scan")))
        let owner = ExplorerWindowViewController(initialURL: root)
        let report = ScanResultsWindowController(results, owner: owner)
        let content = try #require(report.window?.contentView)
        content.layoutSubtreeIfNeeded()
        func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(descendants) }
        let table = try #require(descendants(content).compactMap { $0 as? NSTableView }.first)
        #expect(table.numberOfRows == 2 && table.visibleRect.height > 0)
        table.selectRowIndexes([0], byExtendingSelection: false)
        let reveal = try #require(descendants(content).compactMap { $0 as? NSButton }
            .first { $0.title == L10n.text("Open Containing Folder") })
        reveal.performClick(nil)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(descendants(content).compactMap { $0 as? NSTextField }.contains { $0.stringValue.contains(L10n.text("Location not found")) })
        table.selectRowIndexes([1], byExtendingSelection: false)
        #expect(reveal.isEnabled)
    }
}

extension ScanResultsTests {
    @Test func revealOpensParentAndSelectsFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("example.txt")
        try Data().write(to: file)
        let controller = ExplorerWindowViewController(initialURL: nil)
        let window = NSWindow(contentViewController: controller)
        defer { window.contentViewController = nil }
        let original = controller.currentBrowser
        controller.revealInNewTab(file)
        let browser = try #require(controller.currentBrowser)
        #expect(browser !== original)
        let list = try #require(browser.children.compactMap { $0 as? FileListViewController }.first)
        for _ in 0..<200 where list.selectedItems.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(list.selectedItems.first?.url.standardizedFileURL == file.standardizedFileURL)
    }
}
