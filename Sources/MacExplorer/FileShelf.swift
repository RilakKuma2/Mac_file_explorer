import AppKit

extension Notification.Name {
    static let explorerActiveBrowserChanged = Notification.Name("ExplorerActiveBrowserChanged")
    static let explorerFileShelfDidChange = Notification.Name("ExplorerFileShelfDidChange")
}

final class FileShelf {
    static let shared = FileShelf()
    private static let defaultsKey = "ExplorerFileShelfPaths"

    private let defaults: UserDefaults
    private(set) var urls: [URL]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let paths = defaults.stringArray(forKey: Self.defaultsKey) ?? []
        // A disconnected volume is not a request to delete persistent entries.
        // Supplying isDirectory avoids probing every stored path on startup.
        urls = paths.map { URL(fileURLWithPath: $0, isDirectory: false) }
    }

    static func transferItems(_ urls: [URL], selection: IndexSet, available: Set<URL>) -> [URL] {
        let candidates = selection.isEmpty ? urls : selection.compactMap { urls.indices.contains($0) ? urls[$0] : nil }
        return candidates.filter(available.contains)
    }

    static func availableItems(in urls: [URL]) -> [URL] {
        urls.filter { !Task.isCancelled && FileSystemService.entryExists(at: $0) }
    }

    func add(_ newURLs: [URL]) {
        var seen = Set(urls.map { $0.standardizedFileURL.path })
        for url in newURLs where url.isFileURL {
            if seen.insert(url.standardizedFileURL.path).inserted { urls.append(url) }
        }
        changed()
    }

    func remove(at indexes: IndexSet) {
        for index in indexes.sorted(by: >) where urls.indices.contains(index) { urls.remove(at: index) }
        changed()
    }

    func remove(_ removedURLs: [URL]) {
        let paths = Set(removedURLs.map { $0.standardizedFileURL.path })
        urls.removeAll { paths.contains($0.standardizedFileURL.path) }
        changed()
    }

    func clear() {
        urls.removeAll()
        changed()
    }

    private func changed() {
        persist()
        NotificationCenter.default.post(name: .explorerFileShelfDidChange, object: nil)
    }

    private func persist() {
        defaults.set(urls.map(\.path), forKey: Self.defaultsKey)
    }
}

final class ShelfDropButton: NSButton {
    var onURLsDropped: (([URL]) -> Void)?
    private var observer: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
        observer = NotificationCenter.default.addObserver(
            forName: .explorerFileShelfDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in self?.refreshShelfCount() }
        refreshShelfCount()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggedURLs(from: sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = draggedURLs(from: sender)
        guard !urls.isEmpty else { return false }
        onURLsDropped?(urls)
        return true
    }

    func refreshShelfCount() {
        let count = FileShelf.shared.urls.count
        toolTip = count == 0
            ? L10n.text("File Shelf — drop files here")
            : String(format: L10n.text("File Shelf — %d items"), count)
    }

    private func draggedURLs(from info: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
    }
}

final class FileShelfWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = FileShelfWindowController()

    private let tableView = NSTableView()
    private let countLabel = NSTextField(labelWithString: "")
    private let copyButton = NSButton()
    private let moveButton = NSButton()
    private let removeButton = NSButton()
    private weak var browser: MainViewController?
    private weak var ownerWindow: NSWindow?
    private let destinationLabel = NSTextField(labelWithString: "")
    private let pin = NSButton(checkboxWithTitle: L10n.text("Pin destination"), target: nil, action: nil)
    private var pinnedFolder: URL?
    private(set) var destination: URL?
    private var observer: NSObjectProtocol?
    private var volumeObservers: [NSObjectProtocol] = []
    private var displayedURLs: [URL] = []
    private var available: Set<URL> = []
    private var availabilityTask: Task<Void, Never>?

    init() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 400),
            styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = L10n.text("File Shelf")
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.minSize = NSSize(width: 440, height: 280)
        super.init(window: panel)
        panel.contentView = makeContentView()
        observer = NotificationCenter.default.addObserver(
            forName: .explorerFileShelfDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in self?.reload() }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            volumeObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard self?.window?.isVisible == true else { return }
                self?.reload()
            })
        }
        for name in [NSWindow.didBecomeMainNotification, NSWindow.willCloseNotification, .explorerActiveBrowserChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(browserChanged(_:)), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(panelBecameKey),
                                               name: NSWindow.didBecomeKeyNotification, object: panel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        availabilityTask?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        for token in volumeObservers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
    }

    @objc private func panelBecameKey() { reload() }

    @objc private func browserChanged(_ note: Notification) {
        guard let window = note.object as? NSWindow,
              let explorer = window.contentViewController as? ExplorerWindowViewController else { return }
        if note.name == NSWindow.willCloseNotification {
            if ownerWindow === window { follow(nil) }
        } else if note.name == NSWindow.didBecomeMainNotification || window.isMainWindow
                    || ownerWindow === window {
            follow(note.userInfo?["browser"] as? MainViewController ?? explorer.currentBrowser)
        }
    }

    func follow(_ browser: MainViewController?) {
        self.browser = browser
        ownerWindow = browser?.isViewLoaded == true ? browser?.view.window : nil
        destination = pinnedFolder ?? browser?.currentLocation.folderURL
        destinationLabel.stringValue = destination.map { L10n.text("Destination") + "  ›  " + $0.path }
            ?? L10n.text("Select a destination folder")
        destinationLabel.toolTip = destination?.path
        pin.isEnabled = destination != nil
        updateButtons()
    }

    @objc func pinChanged(_ sender: NSButton) {
        pinnedFolder = sender.state == .on ? destination : nil
        follow(browser)
    }

    func present(for browser: MainViewController) {
        follow(browser)
        reload()
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func makeContentView() -> NSView {
        let root = NSView()
        let header = NSStackView()
        header.translatesAutoresizingMaskIntoConstraints = false
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8
        root.addSubview(header)
        countLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        header.addArrangedSubview(countLabel)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        header.addArrangedSubview(spacer)
        let addButton = NSButton(title: L10n.text("Add Selection"), target: self, action: #selector(addSelection(_:)))
        header.addArrangedSubview(addButton)
        let clearButton = NSButton(title: L10n.text("Clear"), target: self, action: #selector(clearShelf(_:)))
        header.addArrangedSubview(clearButton)

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        root.addSubview(scroll)
        let nameColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        nameColumn.title = L10n.text("Name")
        nameColumn.width = 210
        let pathColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("path"))
        pathColumn.title = L10n.text("Location")
        pathColumn.width = 320
        tableView.addTableColumn(nameColumn)
        tableView.addTableColumn(pathColumn)
        tableView.headerView = nil
        tableView.rowHeight = 31
        tableView.allowsMultipleSelection = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(openShelfItem(_:))
        scroll.documentView = tableView

        pin.target = self
        pin.action = #selector(pinChanged(_:))
        destinationLabel.lineBreakMode = .byTruncatingMiddle
        destinationLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        destinationLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let target = NSStackView(views: [destinationLabel, pin])
        target.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(target)

        let footer = NSStackView()
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 8
        root.addSubview(footer)
        removeButton.title = L10n.text("Remove from Shelf")
        removeButton.target = self
        removeButton.action = #selector(removeSelected(_:))
        footer.addArrangedSubview(removeButton)
        let footerSpacer = NSView()
        footerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footer.addArrangedSubview(footerSpacer)
        copyButton.title = L10n.text("Copy Here")
        copyButton.target = self
        copyButton.action = #selector(copyHere(_:))
        footer.addArrangedSubview(copyButton)
        moveButton.title = L10n.text("Move Here")
        moveButton.target = self
        moveButton.action = #selector(moveHere(_:))
        footer.addArrangedSubview(moveButton)

        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 10),
            scroll.bottomAnchor.constraint(equalTo: target.topAnchor, constant: -10),
            target.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -10),
            target.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
            target.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12)
        ])
        return root
    }

    private func reload() {
        availabilityTask?.cancel()
        let urls = FileShelf.shared.urls
        let selected = Set(tableView.selectedRowIndexes.compactMap {
            displayedURLs.indices.contains($0) ? displayedURLs[$0] : nil
        })
        displayedURLs = urls
        available.formIntersection(urls)
        tableView.reloadData()
        tableView.selectRowIndexes(IndexSet(urls.indices.filter { selected.contains(urls[$0]) }), byExtendingSelection: false)
        updateButtons()
        availabilityTask = Task.detached(priority: .userInitiated) { [weak self] in
            let entries = Set(FileShelf.availableItems(in: urls))
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled, FileShelf.shared.urls == urls else { return }
                self.available = entries
                self.tableView.reloadData()
                self.updateButtons()
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { FileShelf.shared.urls.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard FileShelf.shared.urls.indices.contains(row), let tableColumn else { return nil }
        let url = FileShelf.shared.urls[row]
        let identifier = tableColumn.identifier
        let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView) ?? {
            let cell = NSTableCellView()
            cell.identifier = identifier
            let field = NSTextField(labelWithString: "")
            field.translatesAutoresizingMaskIntoConstraints = false
            field.lineBreakMode = .byTruncatingMiddle
            cell.textField = field
            cell.addSubview(field)
            if identifier.rawValue == "name" {
                let image = NSImageView()
                image.translatesAutoresizingMaskIntoConstraints = false
                image.imageScaling = .scaleProportionallyDown
                cell.imageView = image
                cell.addSubview(image)
                NSLayoutConstraint.activate([
                    image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 7),
                    image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    image.widthAnchor.constraint(equalToConstant: 20),
                    image.heightAnchor.constraint(equalToConstant: 20),
                    field.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 7)
                ])
            } else {
                field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8).isActive = true
            }
            NSLayoutConstraint.activate([
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
            return cell
        }()
        let online = available.contains(url)
        cell.toolTip = online ? url.path : L10n.text("Unavailable") + " · " + url.path
        if !online {
            cell.textField?.textColor = .disabledControlTextColor
            cell.textField?.stringValue = identifier.rawValue == "name"
                ? url.lastPathComponent : L10n.text("Unavailable") + " · " + url.deletingLastPathComponent().path
            cell.imageView?.image = NSImage(systemSymbolName: "externaldrive.badge.exclamationmark",
                                            accessibilityDescription: L10n.text("Unavailable"))
        } else if identifier.rawValue == "name" {
            cell.textField?.stringValue = FileManager.default.displayName(atPath: url.path)
            cell.textField?.textColor = .labelColor
            cell.imageView?.image = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            cell.textField?.stringValue = url.deletingLastPathComponent().path
            cell.textField?.textColor = .secondaryLabelColor
            cell.textField?.font = .systemFont(ofSize: 11)
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard FileShelf.shared.urls.indices.contains(row) else { return nil }
        let url = FileShelf.shared.urls[row]
        return available.contains(url) ? url as NSURL : nil
    }

    private var transferItems: [URL] {
        FileShelf.transferItems(displayedURLs, selection: tableView.selectedRowIndexes, available: available)
    }

    private func updateButtons() {
        let count = transferItems.count
        let all = tableView.selectedRowIndexes.isEmpty
        let enabled = count > 0 && browser != nil && destination != nil
        countLabel.stringValue = String(format: L10n.text("%d items staged"), displayedURLs.count)
        if !all && count == 0 { countLabel.stringValue = L10n.text("Selection unavailable") }
        copyButton.title = String(format: L10n.text(all ? "Copy all (%d)" : "Copy selected (%d)"), count)
        moveButton.title = String(format: L10n.text(all ? "Move all (%d)" : "Move selected (%d)"), count)
        copyButton.isEnabled = enabled
        moveButton.isEnabled = enabled
        removeButton.isEnabled = !all
    }

    @objc private func addSelection(_ sender: Any?) { browser?.addSelectionToShelf(sender) }
    @objc private func clearShelf(_ sender: Any?) { FileShelf.shared.clear() }
    @objc private func removeSelected(_ sender: Any?) { FileShelf.shared.remove(at: tableView.selectedRowIndexes) }
    @objc private func copyHere(_ sender: Any?) { transfer(.copy) }
    @objc private func moveHere(_ sender: Any?) { transfer(.move) }

    private func transfer(_ kind: FileTransferKind) {
        guard let destination else { return }
        browser?.acceptShelfItems(transferItems, kind: kind, destination: destination)
    }

    @objc private func openShelfItem(_ sender: Any?) {
        guard FileShelf.shared.urls.indices.contains(tableView.clickedRow) else { return }
        let url = FileShelf.shared.urls[tableView.clickedRow]
        guard available.contains(url) else { reload(); return }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            browser?.navigate(to: url)
        } else {
            NSWorkspace.shared.open(url)
        }
    }
}
