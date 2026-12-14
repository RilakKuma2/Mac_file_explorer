import AppKit

@MainActor
enum FileReportPresenter {
    static func remaining(_ summary: TransferSummary, in window: NSWindow?) {
        present(title: L10n.text("View remaining items"), summary: summary.text,
                output: summary.remaining.map(\.path).joined(separator: "\n"),
                size: NSSize(width: 540, height: 220), in: window)
    }

    static func checksums(_ values: [(url: URL, digest: String)], in window: NSWindow?) {
        present(
            title: L10n.text("SHA-256 Checksum"),
            summary: String(format: L10n.text("Calculated checksums for %d items."), values.count),
            output: values.map { "\($0.digest)  \($0.url.lastPathComponent)" }.joined(separator: "\n"),
            size: NSSize(width: 540, height: 190),
            in: window
        )
    }

    static func comparison(_ report: FolderComparisonReport, left: URL, right: URL, in window: NSWindow?) {
        present(
            title: L10n.text("Folder Comparison"),
            summary: report.summary,
            output: "\(L10n.text("Left")): \(left.path)\n\(L10n.text("Right")): \(right.path)\n\n\(report.text)",
            size: NSSize(width: 620, height: 300),
            in: window
        )
    }

    static func duplicates(_ report: DuplicateFinderReport, root: URL, in window: NSWindow?) {
        present(
            title: L10n.text("Duplicate Files"),
            summary: report.summary,
            output: "\(L10n.text("Location")): \(root.path)\n\(L10n.text("Scanned files")): \(report.scannedFileCount)\n\n\(report.text)",
            size: NSSize(width: 620, height: 320),
            in: window
        )
    }

    private static func present(title: String, summary: String, output: String, size: NSSize, in window: NSWindow?) {
        let textView = NSTextView(frame: NSRect(origin: .zero, size: size))
        textView.string = output
        textView.isEditable = false
        textView.isSelectable = true
        textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        let scrollView = NSScrollView(frame: textView.frame)
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true

        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = summary
        alert.addButton(withTitle: L10n.text("Copy"))
        alert.addButton(withTitle: L10n.text("Done"))
        alert.accessoryView = scrollView
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(output, forType: .string)
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: completion) }
        else { completion(alert.runModal()) }
    }
}
