import AppKit
import Testing
@testable import MacExplorer

@MainActor
struct ActionPanelTests {
    final class Receiver: NSObject {
        var calls = 0
        @objc func run(_ sender: Any?) { calls += 1 }
    }

    @Test func keyboardSelection() throws {
        let panel = ActionPanelWindowController()
        let receiver = Receiver()
        let root = NSMenu()
        let menu = NSMenu(title: "Test")
        menu.autoenablesItems = false
        let group = NSMenuItem()
        root.addItem(group)
        group.submenu = menu
        for index in 0..<40 {
            let entry = menu.addItem(withTitle: "Action \(index)", action: #selector(Receiver.run(_:)), keyEquivalent: "")
            entry.target = receiver
            entry.isEnabled = index != 0
            entry.isHidden = index == 1
        }
        panel.window?.contentView?.layoutSubtreeIfNeeded()
        panel.reloadActions(from: root)
        let table = panel.tableView
        #expect(table.numberOfRows == 38)
        let editor = NSTextView()
        for _ in 0..<25 {
            _ = panel.control(table, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:)))
        }
        #expect(table.selectedRow == 25)
        #expect(NSLocationInRange(table.selectedRow, table.rows(in: table.visibleRect)))
        for _ in 0..<30 {
            _ = panel.control(table, textView: editor, doCommandBy: #selector(NSResponder.moveUp(_:)))
        }
        #expect(table.selectedRow == 0)
        #expect(NSLocationInRange(0, table.rows(in: table.visibleRect)))
        menu.items[2].isEnabled = false
        _ = panel.control(table, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(receiver.calls == 0)
        menu.items.forEach { $0.isEnabled = false }
        panel.reloadActions(from: root)
        #expect(table.selectedRow == -1 && table.numberOfRows == 0)
    }
}
