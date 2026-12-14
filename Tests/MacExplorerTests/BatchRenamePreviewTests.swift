import AppKit
import Testing
@testable import MacExplorer

@MainActor
struct BatchRenamePreviewTests {
    @Test func numbers() throws {
        for invalid in ["1O", "", "999999999999999999999", String(Int.max)] {
            #expect(throws: FileSystemServiceError.self) {
                try BatchRenameAccessoryView.startingNumber(invalid, count: 2)
            }
        }
        #expect(try BatchRenameAccessoryView.startingNumber("10", count: 2) == 10)
    }

    @Test func previewAndApplyAgree() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let items = try ["one.txt", "two.md"].map { name in
            let url = folder.appendingPathComponent(name)
            try Data().write(to: url)
            return FileItem(url: url, resourceValues: try url.resourceValues(forKeys: [.isDirectoryKey]))
        }
        func all(_ v: NSView) -> [NSView] { v.subviews + v.subviews.flatMap(all) }
        let view = BatchRenameAccessoryView()
        let button = NSButton()
        view.configure(items: items, applyButton: button)
        let controls = all(view)
        let mode = try #require(controls.compactMap { $0 as? NSPopUpButton }.first)
        mode.selectItem(at: 2)
        _ = mode.sendAction(mode.action, to: mode.target)
        let fields = controls.compactMap { $0 as? NSTextField }.filter { $0.isEditable }
        let start = try #require(fields.first { $0.stringValue == "1" })
        try #require(fields.first).stringValue = "Project"
        start.stringValue = "1O"
        view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        #expect(!button.isEnabled)
        start.stringValue = "10"
        let conflict = folder.appendingPathComponent("Project 10.txt")
        try Data().write(to: conflict)
        view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(!button.isEnabled && view.validatedNames == nil)
        try FileManager.default.removeItem(at: conflict)
        view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        for _ in 0..<100 where !button.isEnabled { try await Task.sleep(nanoseconds: 10_000_000) }
        let names = try #require(view.validatedNames)
        #expect(names == ["Project 10.txt", "Project 11.md"])
        let changed = try FileSystemService.shared.batchRename(Array(zip(items.map(\.url), names)))
        #expect(changed.map(\.lastPathComponent) == names)
    }
}
