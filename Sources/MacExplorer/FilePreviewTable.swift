import AppKit

/// Only format the rows visible in the sheet, even for very large batches.
final class FilePreviewTable: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    let table = NSTableView()
    var selectionChanged: (() -> Void)?
    private var count = 0
    private var value: (Int, Int) -> String = { _, _ in "" }

    init(headings: [String], height: CGFloat, rowHeight: CGFloat = 24) {
        super.init(frame: NSRect(x: 0, y: 0, width: 520, height: height))
        hasVerticalScroller = true
        borderType = .bezelBorder
        table.rowHeight = rowHeight
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        for (i, heading) in headings.enumerated() {
            let column = NSTableColumn(identifier: .init(String(i)))
            column.title = heading
            column.width = 245
            column.minWidth = 100
            table.addTableColumn(column)
        }
        table.delegate = self
        table.dataSource = self
        documentView = table
        table.sizeToFit()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func display(count: Int, value: @escaping (Int, Int) -> String) {
        self.count = count
        self.value = value
        table.reloadData()
    }

    func tableViewSelectionDidChange(_ notification: Notification) { selectionChanged?() }

    func numberOfRows(in tableView: NSTableView) -> Int { count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier, let column = Int(id.rawValue) else { return nil }
        let field = tableView.makeView(withIdentifier: id, owner: self) as? NSTextField ?? NSTextField(labelWithString: "")
        field.identifier = id
        field.lineBreakMode = .byTruncatingMiddle
        field.maximumNumberOfLines = 2
        field.font = .systemFont(ofSize: 12)
        field.stringValue = value(row, column)
        field.alignment = .left
        field.toolTip = field.stringValue
        return field
    }
}

extension TransferConflicts {
    @MainActor func preview() -> FilePreviewTable {
        let table = FilePreviewTable(headings: [L10n.text("Source"), L10n.text("Destination")],
                                     height: CGFloat(min(5, pairs.count)) * 44 + 34, rowHeight: 42)
        table.display(count: pairs.count) { [pairs] index, column in
            let pair = pairs[index]
            let url = column == 0 ? pair.source : pair.target
            let revision = column == 0 ? pair.incoming : pair.existing
            let bytes = revision?.byteCount.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            let date = revision?.modificationDate.formatted(date: .abbreviated, time: .standard)
            return url.path + "\n" + [bytes, date].compactMap { $0 }.joined(separator: " · ")
        }
        return table
    }
}
