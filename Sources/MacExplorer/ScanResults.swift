import AppKit

struct ScanResults {
    struct Row {
        let group: String
        let url: URL
    }

    let title: String
    let summary: String
    let scope: String
    let rows: [Row]
    let fullText: () -> String

    init(_ report: DuplicateFinderReport, root: URL) {
        title = L10n.text("Duplicate Files")
        summary = report.summary
        let header = L10n.text("Location") + " · " + root.path + "\n"
            + L10n.text("Scanned files") + " · \(report.scannedFileCount)"
        scope = header
        var entries: [Row] = []
        for (index, group) in report.groups.enumerated() {
            if Task.isCancelled { break }
            let label = "#\(index + 1) · " + ByteCountFormatter.string(fromByteCount: group.size, countStyle: .file)
            for url in group.urls { entries.append(Row(group: label, url: url)) }
        }
        rows = entries
        fullText = { header + "\n\n" + report.text }
    }

    init(_ report: FolderComparisonReport, left: URL, right: URL) {
        title = L10n.text("Folder Comparison")
        summary = report.unreadableCount > 0
            ? report.summary + " " + String(format: L10n.text("Could not compare %d items."), report.unreadableCount)
            : report.summary
        let header = L10n.text("Left") + " · " + left.path + "\n" + L10n.text("Right") + " · " + right.path
        scope = header
        var entries: [Row] = []
        func append(_ paths: [String], in root: URL, group: String) {
            for path in paths {
                if Task.isCancelled { break }
                entries.append(Row(group: group, url: root.appendingPathComponent(path, isDirectory: false)))
            }
        }
        append(report.leftOnly, in: left, group: L10n.text("Only on left"))
        append(report.rightOnly, in: right, group: L10n.text("Only on right"))
        let different = L10n.text("Different") + " · "
        let lhs = different + L10n.text("Left")
        let rhs = different + L10n.text("Right")
        for path in report.different {
            if Task.isCancelled { break }
            entries.append(Row(group: lhs, url: left.appendingPathComponent(path, isDirectory: false)))
            entries.append(Row(group: rhs, url: right.appendingPathComponent(path, isDirectory: false)))
        }
        rows = entries
        fullText = { header + "\n\n" + report.formatted(limit: .max) }
    }
}

final class ScanResultsWindowController: NSWindowController, NSWindowDelegate {
    private static var openReports: [ScanResultsWindowController] = []
    private let results: ScanResults
    private let list = FilePreviewTable(headings: [L10n.text("Group"), L10n.text("Path")], height: 300)
    private let copyPath = NSButton()
    private let reveal = NSButton()
    private let feedback = NSTextField(labelWithString: "")
    private weak var explorer: ExplorerWindowViewController?
    private var lookup: Task<Void, Never>?

    static func present(_ results: ScanResults, owner: ExplorerWindowViewController) {
        let controller = ScanResultsWindowController(results, owner: owner)
        openReports.append(controller)
        controller.window?.center()
        controller.showWindow(nil)
    }

    init(_ results: ScanResults, owner: ExplorerWindowViewController) {
        self.results = results
        self.explorer = owner
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 740, height: 510),
                            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init(window: panel)
        panel.title = results.title
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 580, height: 355)
        panel.delegate = self
        let root = NSView()
        panel.contentView = root
        let summary = NSTextField(wrappingLabelWithString: results.summary)
        summary.font = .systemFont(ofSize: 14, weight: .semibold)
        let scope = NSTextField(wrappingLabelWithString: results.scope)
        scope.maximumNumberOfLines = 2
        scope.lineBreakMode = .byTruncatingMiddle
        scope.toolTip = results.scope
        scope.textColor = .secondaryLabelColor
        list.table.tableColumns.first?.width = 165
        list.table.tableColumns.first?.resizingMask = .userResizingMask
        list.table.allowsMultipleSelection = true
        list.table.target = self
        list.table.doubleAction = #selector(openFolder)
        list.selectionChanged = { [weak self] in self?.refreshSelection() }
        list.display(count: results.rows.count) { [rows = results.rows] row, column in
            column == 0 ? rows[row].group : rows[row].url.path
        }
        let copyAll = NSButton(title: L10n.text("Copy All"), target: self, action: #selector(copyReport))
        copyPath.title = L10n.text("Copy Path")
        copyPath.target = self
        copyPath.action = #selector(copySelection)
        reveal.title = L10n.text("Open Containing Folder")
        reveal.target = self
        reveal.action = #selector(openFolder)
        feedback.textColor = .systemRed
        feedback.lineBreakMode = .byTruncatingMiddle
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let controls = NSStackView(views: [copyAll, spacer, copyPath, reveal])
        let stack = NSStackView(views: [summary, scope, list, feedback, controls])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        list.setContentHuggingPriority(.defaultLow, for: .vertical)
        for view in stack.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14)
        ])
        refreshSelection()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var selection: [URL] { list.table.selectedRowIndexes.map { results.rows[$0].url } }

    private func refreshSelection() {
        lookup?.cancel()
        feedback.stringValue = ""
        copyPath.isEnabled = list.table.numberOfSelectedRows > 0
        reveal.isEnabled = list.table.numberOfSelectedRows == 1 && explorer != nil
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc private func copyReport() { copy(results.fullText()) }
    @objc private func copySelection() { copy(selection.map(\.path).joined(separator: "\n")) }

    @objc private func openFolder() {
        guard selection.count == 1, let file = selection.first else { return }
        lookup?.cancel()
        lookup = Task { [weak self] in
            let exists = await Task.detached { FileSystemService.entryExists(at: file) }.value
            guard !Task.isCancelled, let self else { return }
            guard exists, let owner = self.explorer, let window = owner.view.window else {
                self.feedback.stringValue = L10n.text("Location not found") + " · " + file.path
                return
            }
            owner.revealInNewTab(file)
            window.makeKeyAndOrderFront(nil)
        }
    }

    func windowWillClose(_ notification: Notification) {
        lookup?.cancel()
        Self.openReports.removeAll { $0 === self }
    }
}

/// A separate cancellable task per scan type, independent of selection/status changes.
final class ScanProgressView: NSStackView {
    private let label = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private var task: Task<ScanResults, Never>?

    init() {
        super.init(frame: .zero)
        orientation = .horizontal
        edgeInsets = .init(top: 3, left: 10, bottom: 3, right: 10)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spinner.style = .spinning
        spinner.controlSize = .small
        addArrangedSubview(spinner)
        addArrangedSubview(label)
        addArrangedSubview(NSButton(title: L10n.text("Stop"), target: self, action: #selector(stop)))
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { task?.cancel() }

    func run(title: String, work: @escaping @Sendable () -> ScanResults, completion: @escaping (ScanResults) -> Void) {
        task?.cancel()
        label.stringValue = title
        label.toolTip = title
        isHidden = false
        spinner.startAnimation(nil)
        let operation = Task.detached(priority: .userInitiated, operation: work)
        task = operation
        Task { @MainActor [weak self] in
            let report = await operation.value
            guard let self, !operation.isCancelled else { return }
            self.task = nil
            self.spinner.stopAnimation(nil)
            self.isHidden = true
            completion(report)
        }
    }

    @objc func stop() {
        task?.cancel()
        task = nil
        spinner.stopAnimation(nil)
        isHidden = true
    }
}
