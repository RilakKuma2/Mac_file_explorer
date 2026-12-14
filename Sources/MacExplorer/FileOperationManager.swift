import AppKit
import Darwin

enum FileTransferKind {
    case copy
    case move

    var windowTitle: String {
        switch self {
        case .copy: return L10n.text("Copying items")
        case .move: return L10n.text("Moving items")
        }
    }

    var currentItemPrefix: String {
        switch self {
        case .copy: return L10n.text("Copying")
        case .move: return L10n.text("Moving")
        }
    }
}

enum FileConflictPolicy: Equatable {
    case keepBoth
    case replace
    case skip
}

enum FileTransferError: LocalizedError {
    case cancelled
    case destinationInsideSource
    case folderReplacementWouldDiscardContents

    var errorDescription: String? {
        switch self {
        case .cancelled: return L10n.text("The file operation was cancelled.")
        case .destinationInsideSource:
            return L10n.text("A folder can’t be copied or moved into itself or one of its subfolders.")
        case .folderReplacementWouldDiscardContents:
            return L10n.text("An existing folder cannot be replaced safely.")
        }
    }
}

struct TransferConflicts {
    struct Pair {
        let source: URL
        let incoming: FileEntryRevision?
        let target: URL
        let existing: FileEntryRevision
    }

    private(set) var pairs: [Pair] = []
    var existing: [String: FileEntryRevision] = [:]
    var hasDirectory = false
    var hasRepeatedName = false
    var allowsReplacement: Bool { !hasDirectory && !hasRepeatedName }

    init(sources: [URL], destination: URL, includePreview: Bool = false) {
        let sensitive = (try? destination.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames) == true
        var reserved = Set<String>()
        for source in sources {
            let name = source.lastPathComponent
            let key = sensitive ? name : name.folding(options: .caseInsensitive, locale: nil)
            if !reserved.insert(key).inserted { hasRepeatedName = true }
            let target = destination.appendingPathComponent(name)
            guard target.standardizedFileURL != source.standardizedFileURL,
                  let identity = FileEntryRevision(at: target) else { continue }
            if includePreview {
                pairs.append(Pair(source: source, incoming: FileEntryRevision(at: source), target: target, existing: identity))
            }
            existing[target.path] = identity
            if Self.isDirectory(target) { hasDirectory = true }
        }
    }

    static func isDirectory(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeDirectory
    }
}

struct TransferSummary {
    enum Reason { case skipped, cancelled, failed }
    let kind: FileTransferKind
    let reason: Reason
    let completed: Int
    let remaining: [URL]

    init?(kind: FileTransferKind, sources: [URL], result: FileTransferResult?, reason: Reason) {
        let remaining = result?.remainingSources ?? sources
        guard !remaining.isEmpty, result != nil || reason == .cancelled else { return nil }
        self.kind = kind
        self.reason = reason
        self.remaining = remaining
        completed = kind == .move ? result?.completedMoves.count ?? 0 : result?.createdURLs.count ?? 0
    }

    var text: String {
        let status: String
        switch reason {
        case .skipped: status = L10n.text("Skipped")
        case .cancelled: status = L10n.text("Cancelled")
        case .failed: status = L10n.text("Incomplete transfer")
        }
        return (kind == .move ? L10n.text("Move") : L10n.text("Copy")) + " · "
            + String(format: L10n.text("%d completed"), completed)
            + " · " + status + " · " + String(format: L10n.text("%d remaining"), remaining.count)
    }
}

struct FileTransferSnapshot {
    let hasStarted: Bool
    let isPrepared: Bool
    let currentItem: String
    let completedBytes: Int64
    let totalBytes: Int64
    let isCancelled: Bool
    let isPaused: Bool

    var fractionCompleted: Double {
        guard isPrepared, totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(completedBytes) / Double(totalBytes)))
    }
}

struct FileTransferResult {
    let moveIdentities: [URL: FileEntryIdentity]
    let creationHistory: CreatedItemsHistoryState?
    let createdURLs: [URL]
    let completedMoves: [(source: URL, destination: URL)]
    let remainingSources: [URL]

    init(
        createdURLs: [URL],
        completedMoves: [(source: URL, destination: URL)],
        moveIdentities: [URL: FileEntryIdentity] = [:],
        creationHistory: CreatedItemsHistoryState? = nil,
        remainingSources: [URL] = []
    ) {
        self.moveIdentities = moveIdentities
        self.creationHistory = creationHistory
        self.createdURLs = createdURLs
        self.completedMoves = completedMoves
        self.remainingSources = remainingSources
    }
}

struct FileTransferPartialFailure: LocalizedError {
    let underlyingError: Error
    let partialResult: FileTransferResult

    var errorDescription: String? { underlyingError.localizedDescription }
}

final class FileTransferTask {
    let id = UUID()
    let kind: FileTransferKind
    let sources: [URL]
    let destinationDirectory: URL
    let conflictPolicy: FileConflictPolicy
    let progress = Progress(totalUnitCount: 1)

    private let manager: FileManager
    private let approvedReplacements: [String: FileEntryRevision]?
    private let sameVolume: (URL, URL) -> Bool
    // Only accessed synchronously on the copyfile worker.
    private var copyError: NSError?
    private let stateLock = NSCondition()
    private var hasStarted = false
    private var isPaused = false
    private var prepared = false
    private var currentItem = ""
    private var completedBytes: Int64 = 0
    private var totalBytes: Int64 = 1
    private var sourceBaseBytes: Int64 = 0
    private var sourceExpectedBytes: Int64 = 0
    private var sourceReportedBytes: Int64 = 0
    private var copiedByPath: [String: Int64] = [:]

    init(
        kind: FileTransferKind,
        sources: [URL],
        destinationDirectory: URL,
        conflictPolicy: FileConflictPolicy = .keepBoth,
        fileManager: FileManager = .default,
        approvedReplacements: [String: FileEntryRevision]? = nil,
        sameVolume: @escaping (URL, URL) -> Bool = FileTransferTask.isOnSameVolume
    ) {
        self.kind = kind
        self.sources = sources
        self.destinationDirectory = destinationDirectory
        self.conflictPolicy = conflictPolicy
        self.manager = fileManager
        self.sameVolume = sameVolume
        self.approvedReplacements = approvedReplacements
        progress.isCancellable = true
        progress.isPausable = true
    }

    func cancel() {
        progress.cancel()
        stateLock.lock()
        stateLock.broadcast()
        stateLock.unlock()
    }

    func pause() {
        stateLock.lock()
        guard !progress.isCancelled, !isPaused else {
            stateLock.unlock()
            return
        }
        isPaused = true
        stateLock.unlock()
        progress.pause()
    }

    func resume() {
        stateLock.lock()
        guard isPaused else {
            stateLock.unlock()
            return
        }
        isPaused = false
        stateLock.broadcast()
        stateLock.unlock()
        progress.resume()
    }

    func snapshot() -> FileTransferSnapshot {
        stateLock.lock()
        defer { stateLock.unlock() }
        return FileTransferSnapshot(
            hasStarted: hasStarted,
            isPrepared: prepared,
            currentItem: currentItem,
            completedBytes: completedBytes,
            totalBytes: totalBytes,
            isCancelled: progress.isCancelled,
            isPaused: isPaused
        )
    }

    func run() throws -> FileTransferResult {
        stateLock.lock()
        hasStarted = true
        stateLock.unlock()
        try waitUntilRunnable()
        for source in sources where isDirectory(source) {
            let sourcePath = source.resolvingSymlinksInPath().standardizedFileURL.path
            let destinationPath = destinationDirectory.resolvingSymlinksInPath().standardizedFileURL.path
            if sourcePath == "/" || destinationPath == sourcePath || destinationPath.hasPrefix(sourcePath + "/") {
                throw FileTransferError.destinationInsideSource
            }
        }
        var replacements: [String: FileEntryRevision] = [:]
        if conflictPolicy == .replace {
            let conflicts = TransferConflicts(sources: sources, destination: destinationDirectory)
            guard !conflicts.hasDirectory else { throw FileTransferError.folderReplacementWouldDiscardContents }
            guard !conflicts.hasRepeatedName,
                  approvedReplacements == nil || approvedReplacements == conflicts.existing else {
                throw FileSystemServiceError.nameConflict
            }
            replacements = conflicts.existing
        }
        // A move on the same volume is an atomic rename. Recursively calculating a
        // directory's size first can take much longer than the move itself, so cache
        // that decision and skip the unnecessary traversal for those items.
        let usesAtomicMove = sources.map {
            kind == .move && sameVolume($0, destinationDirectory)
        }
        let sourceSizes = try sources.enumerated().map { index, source in
            usesAtomicMove[index] ? 1 : try byteCount(of: source)
        }
        let total = max(1, sourceSizes.reduce(0, +))
        setPrepared(totalBytes: total)

        // Each batch targets one directory. Remember the next suffix without
        // trusting the filesystem to remain unchanged between two copies.
        struct NumberingKey: Hashable {
            let name: String
            let preservesExtension: Bool
        }
        var nextNumbers: [NumberingKey: Int] = [:]
        var results: [URL] = []
        var moveIdentities: [URL: FileEntryIdentity] = [:]
        var snapshots: [URL: CreationSnapshot] = [:]
        func history() -> CreatedItemsHistoryState? {
            guard !results.isEmpty, snapshots.count == results.count else { return nil }
            return CreatedItemsHistoryState(urls: results, recorded: snapshots)
        }
        var completedMoves: [(source: URL, destination: URL)] = []
        var remainingSources: [URL] = []
        var processedSourceCount = 0
        do {
            for (index, source) in sources.enumerated() {
                try waitUntilRunnable()
                let expectedBytes = max(1, sourceSizes[index])
                beginSource(source, expectedBytes: expectedBytes)

                if kind == .move,
                   source.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
                       == destinationDirectory.resolvingSymlinksInPath().standardizedFileURL {
                    finishSource(expectedBytes: expectedBytes)
                    results.append(source)
                    processedSourceCount = index + 1
                    continue
                }

                let requestedDestination = destinationDirectory.appendingPathComponent(source.lastPathComponent)
                let sourceAndDestinationMatch = source.standardizedFileURL == requestedDestination.standardizedFileURL
                let destination: URL
                if conflictPolicy == .keepBoth || sourceAndDestinationMatch {
                    let key = NumberingKey(name: source.lastPathComponent, preservesExtension: !isDirectory(source))
                    destination = FileSystemService.shared.uniqueDestination(
                        named: key.name,
                        in: destinationDirectory,
                        preservingExtension: key.preservesExtension,
                        nextNumber: &nextNumbers[key, default: 2]
                    )
                } else {
                    destination = requestedDestination
                }

                if conflictPolicy == .skip, FileSystemService.entryExists(at: destination) {
                    finishSource(expectedBytes: expectedBytes)
                    remainingSources.append(source)
                    processedSourceCount = index + 1
                    continue
                }

                var backupRecord: (url: URL, revision: FileEntryRevision)?
                if conflictPolicy == .replace, FileSystemService.entryExists(at: destination) {
                    guard let expected = replacements[destination.path],
                          FileEntryRevision(at: destination) == expected,
                          !TransferConflicts.isDirectory(destination) else {
                        throw FileSystemServiceError.nameConflict
                    }
                    let backup = FileSystemService.shared.uniqueDestination(
                        named: ".mac-explorer-replaced-\(UUID().uuidString)",
                        in: destinationDirectory,
                        preservingExtension: false
                    )
                    try manager.moveItem(at: destination, to: backup)
                    guard let backedUp = FileEntryRevision(at: backup), expected.matchesAfterRename(backedUp),
                          !TransferConflicts.isDirectory(backup) else {
                        do { try manager.moveItem(at: backup, to: destination) }
                        catch { throw FileRecoveryError(underlyingError: error, preservedURLs: [backup]) }
                        throw FileSystemServiceError.nameConflict
                    }
                    backupRecord = (backup, backedUp)
                }

                do {
                    if usesAtomicMove[index] {
                        try manager.moveItem(at: source, to: destination)
                    } else {
                        // Publish only a finished copy. Cleanup must never remove an
                        // unrelated entry that appeared at the requested final name.
                        let staging = destinationDirectory.appendingPathComponent(
                            ".mac-explorer-copy-" + UUID().uuidString, isDirectory: true)
                        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
                        defer { try? manager.removeItem(at: staging) }
                        let output = staging.appendingPathComponent("item")
                        let original = kind == .move
                            ? try CreationSnapshot(at: source, checkpoint: waitUntilRunnable) : nil
                        try copyPreservingMetadata(from: source, to: output)
                        try waitUntilRunnable()
                        let copied = kind == .copy && conflictPolicy != .replace
                            ? try CreationSnapshot(at: output, checkpoint: waitUntilRunnable) : nil
                        if let original, try CreationSnapshot(at: source, checkpoint: waitUntilRunnable) != original {
                            throw FileSystemServiceError.nameConflict
                        }
                        try waitUntilRunnable()
                        try manager.moveItem(at: output, to: destination)
                        // Only published entries belong to the undo history of a partial transfer.
                        if let copied { snapshots[destination] = copied }
                        if let original {
                            try retireSource(source, expected: original, published: destination)
                        }
                    }
                } catch {
                    let failure = error
                    if let backupURL = backupRecord?.url {
                        do { try manager.moveItem(at: backupURL, to: destination) }
                        catch {
                            let preserved = (failure as? FileRecoveryError)?.preservedURLs ?? []
                            throw FileRecoveryError(underlyingError: failure, preservedURLs: preserved + [backupURL])
                        }
                    }
                    throw error
                }

                if let backup = backupRecord {
                    guard FileEntryRevision(at: backup.url) == backup.revision else {
                        throw FileRecoveryError(underlyingError: FileSystemServiceError.nameConflict,
                                                preservedURLs: [backup.url, destination])
                    }
                    try manager.removeItem(at: backup.url)
                }
                finishSource(expectedBytes: expectedBytes)
                results.append(destination)
                if kind == .move {
                    moveIdentities[destination] = FileEntryIdentity(at: destination)
                    completedMoves.append((source: source, destination: destination))
                }
                processedSourceCount = index + 1
            }
        } catch {
            remainingSources.append(contentsOf: sources.dropFirst(processedSourceCount))
            let partialResult = FileTransferResult(
                createdURLs: results,
                completedMoves: completedMoves,
                moveIdentities: moveIdentities,
                creationHistory: history(),
                remainingSources: remainingSources
            )
            guard !results.isEmpty || !completedMoves.isEmpty else { throw error }
            throw FileTransferPartialFailure(underlyingError: error, partialResult: partialResult)
        }
        return FileTransferResult(
            createdURLs: results,
            completedMoves: completedMoves,
            moveIdentities: moveIdentities,
            creationHistory: history(),
            remainingSources: remainingSources
        )
    }

    /// A writer may have saved over the source while the destination was
    /// being published. Claim the entry on its own volume, then verify the
    /// claimed version. Never recursively delete through the public name.
    private func retireSource(_ source: URL, expected: CreationSnapshot, published: URL) throws {
        let claimed = source.deletingLastPathComponent()
            .appendingPathComponent(".mac-explorer-move-" + UUID().uuidString, isDirectory: source.hasDirectoryPath)
        try manager.moveItem(at: source, to: claimed)
        do {
            guard try CreationSnapshot(at: claimed, checkpoint: waitUntilRunnable) == expected else {
                throw FileSystemServiceError.nameConflict
            }
            try manager.removeItem(at: claimed)
        } catch {
            let failure = error
            do { try manager.moveItem(at: claimed, to: source) }
            catch {
                throw FileRecoveryError(underlyingError: failure, preservedURLs: [claimed, published])
            }
            // The complete copy may be the only surviving version after a
            // partially failed removal. Never roll it back by deleting it.
            throw FileRecoveryError(underlyingError: failure, preservedURLs: [source, published])
        }
    }

    fileprivate func recordCopyError(_ code: Int32, source: UnsafePointer<CChar>?) {
        guard copyError == nil else { return }
        let info = source.map { [NSFilePathErrorKey: String(cString: $0)] }
        copyError = NSError(domain: NSPOSIXErrorDomain, code: Int(code == 0 ? EIO : code), userInfo: info)
    }

    fileprivate func reportCopyProgress(state: copyfile_state_t?, sourcePath: String?) -> Int32 {
        guard waitForCallback() else { return Int32(COPYFILE_QUIT) }
        guard let state, let sourcePath else { return Int32(COPYFILE_CONTINUE) }
        var copied: off_t = 0
        guard copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied) == 0 else {
            return Int32(COPYFILE_CONTINUE)
        }

        stateLock.lock()
        let value = max(0, Int64(copied))
        let previous = copiedByPath[sourcePath] ?? 0
        if value > previous {
            sourceReportedBytes += value - previous
            copiedByPath[sourcePath] = value
            completedBytes = min(totalBytes, sourceBaseBytes + min(sourceExpectedBytes, sourceReportedBytes))
            progress.completedUnitCount = completedBytes
        }
        stateLock.unlock()
        return waitForCallback() ? Int32(COPYFILE_CONTINUE) : Int32(COPYFILE_QUIT)
    }

    private func copyPreservingMetadata(from source: URL, to destination: URL) throws {
        guard let state = copyfile_state_alloc() else { throw POSIXError(.ENOMEM) }
        defer { copyfile_state_free(state) }

        let callbackPointer = unsafeBitCast(fileTransferCopyCallback, to: UnsafeRawPointer.self)
        let contextPointer = UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque())
        guard copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), callbackPointer) == 0,
              copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), contextPointer) == 0 else {
            throw POSIXError(.EINVAL)
        }

        var flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_EXCL | COPYFILE_NOFOLLOW)
        if isDirectory(source) { flags |= copyfile_flags_t(COPYFILE_RECURSIVE) }
        copyError = nil
        errno = 0
        let result = source.path.withCString { sourcePath in
            destination.path.withCString { destinationPath in
                copyfile(sourcePath, destinationPath, state, flags)
            }
        }
        if let copyError { throw copyError }
        guard result == 0 else {
            if progress.isCancelled || errno == ECANCELED { throw FileTransferError.cancelled }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func byteCount(of source: URL) throws -> Int64 {
        try waitUntilRunnable()
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let values = try source.resourceValues(forKeys: keys)
        if values.isSymbolicLink == true { return 1 }
        if values.isDirectory != true { return max(1, Int64(values.fileSize ?? 0)) }

        var enumerationError: Error?
        guard let enumerator = manager.enumerator(
            at: source,
            includingPropertiesForKeys: Array(keys),
            options: [],
            errorHandler: { _, error in enumerationError = error; return false }
        ) else { throw CocoaError(.fileReadUnknown) }

        var total: Int64 = 0
        for case let url as URL in enumerator {
            try waitUntilRunnable()
            let childValues = try url.resourceValues(forKeys: keys)
            if childValues.isRegularFile == true {
                total += Int64(childValues.fileSize ?? 0)
            }
        }
        if let enumerationError { throw enumerationError }
        return max(1, total)
    }

    private func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    static func isOnSameVolume(_ source: URL, _ destination: URL) -> Bool {
        let sourceIdentifier = try? source.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
        let destinationIdentifier = try? destination.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
        guard let sourceIdentifier, let destinationIdentifier else { return false }
        return String(describing: sourceIdentifier) == String(describing: destinationIdentifier)
    }

    private func setPrepared(totalBytes: Int64) {
        stateLock.lock()
        prepared = true
        self.totalBytes = totalBytes
        progress.totalUnitCount = totalBytes
        progress.completedUnitCount = 0
        stateLock.unlock()
    }

    private func beginSource(_ source: URL, expectedBytes: Int64) {
        stateLock.lock()
        currentItem = source.lastPathComponent
        sourceBaseBytes = completedBytes
        sourceExpectedBytes = expectedBytes
        sourceReportedBytes = 0
        copiedByPath.removeAll(keepingCapacity: true)
        stateLock.unlock()
    }

    private func finishSource(expectedBytes: Int64) {
        stateLock.lock()
        completedBytes = min(totalBytes, sourceBaseBytes + expectedBytes)
        progress.completedUnitCount = completedBytes
        stateLock.unlock()
    }

    private func waitUntilRunnable() throws {
        guard waitForCallback() else { throw FileTransferError.cancelled }
    }

    fileprivate func waitForCallback() -> Bool {
        stateLock.lock()
        while isPaused && !progress.isCancelled {
            stateLock.wait()
        }
        let canContinue = !progress.isCancelled
        stateLock.unlock()
        return canContinue
    }
}

private let fileTransferCopyCallback: copyfile_callback_t = { what, stage, state, source, _, context in
    guard let context else { return Int32(COPYFILE_CONTINUE) }
    let task = Unmanaged<FileTransferTask>.fromOpaque(context).takeUnretainedValue()
    // CONTINUE on ERR makes recursive copyfile silently skip unreadable children.
    if stage == COPYFILE_ERR {
        if !task.progress.isCancelled { task.recordCopyError(errno, source: source) }
        return Int32(COPYFILE_QUIT)
    }
    if what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS {
        return task.reportCopyProgress(
            state: state,
            sourcePath: source.map { String(cString: $0) }
        )
    }
    return task.waitForCallback() ? Int32(COPYFILE_CONTINUE) : Int32(COPYFILE_QUIT)
}

final class FileOperationProgressWindowController: NSWindowController {
    private let task: FileTransferTask
    private weak var parentWindow: NSWindow?
    private let titleLabel = NSTextField(labelWithString: "")
    private let itemLabel = NSTextField(labelWithString: "")
    private let destinationLabel = NSTextField(labelWithString: "")
    private let progressIndicator = NSProgressIndicator()
    private let byteLabel = NSTextField(labelWithString: "")
    private let pauseButton = NSButton()
    private let cancelButton = NSButton()
    private var timer: Timer?
    private var isShown = false

    init(task: FileTransferTask, parentWindow: NSWindow?) {
        self.task = task
        self.parentWindow = parentWindow
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 184),
            styleMask: [.titled, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = task.kind.windowTitle
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        super.init(window: panel)
        panel.contentView = makeContentView()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func showProgress() {
        guard !isShown else { return }
        isShown = true
        guard let window else { return }
        if let parentWindow {
            parentWindow.addChildWindow(window, ordered: .above)
            let parentFrame = parentWindow.frame
            let origin = NSPoint(
                x: parentFrame.midX - window.frame.width / 2,
                y: parentFrame.midY - window.frame.height / 2
            )
            window.setFrameOrigin(origin)
        } else {
            window.center()
        }
        // A background copy should never steal the key window while the user
        // is renaming, searching, or even working in another application.
        // The controls can still become key when the user explicitly clicks
        // the utility panel.
        window.orderFront(nil)
        refreshProgress()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.refreshProgress()
        }
    }

    func finish() {
        guard isShown else { return }
        timer?.invalidate()
        timer = nil
        let shouldRestoreParentKey = window?.isKeyWindow == true && NSApp.isActive
        if let window, let parentWindow {
            parentWindow.removeChildWindow(window)
        }
        close()
        if shouldRestoreParentKey {
            parentWindow?.makeKeyAndOrderFront(nil)
        }
    }

    private func makeContentView() -> NSView {
        let root = NSView()
        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 22, bottom: 18, right: 22)
        root.addSubview(stack)

        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.stringValue = task.kind.windowTitle
        stack.addArrangedSubview(titleLabel)

        itemLabel.lineBreakMode = .byTruncatingMiddle
        itemLabel.textColor = .labelColor
        stack.addArrangedSubview(itemLabel)

        destinationLabel.lineBreakMode = .byTruncatingMiddle
        destinationLabel.textColor = .secondaryLabelColor
        destinationLabel.font = .systemFont(ofSize: 11)
        destinationLabel.stringValue = L10n.text("To") + ": " + task.destinationDirectory.path
        stack.addArrangedSubview(destinationLabel)

        progressIndicator.translatesAutoresizingMaskIntoConstraints = false
        progressIndicator.style = .bar
        progressIndicator.isIndeterminate = true
        progressIndicator.usesThreadedAnimation = true
        progressIndicator.startAnimation(nil)
        stack.addArrangedSubview(progressIndicator)

        let bottom = NSStackView()
        bottom.orientation = .horizontal
        bottom.alignment = .centerY
        bottom.spacing = 10
        byteLabel.textColor = .secondaryLabelColor
        byteLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        bottom.addArrangedSubview(byteLabel)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        bottom.addArrangedSubview(spacer)
        pauseButton.title = L10n.text("Pause")
        pauseButton.bezelStyle = .rounded
        pauseButton.target = self
        pauseButton.action = #selector(togglePause(_:))
        bottom.addArrangedSubview(pauseButton)
        cancelButton.title = L10n.text("Cancel")
        cancelButton.bezelStyle = .rounded
        cancelButton.target = self
        cancelButton.action = #selector(cancelTransfer(_:))
        bottom.addArrangedSubview(cancelButton)
        stack.addArrangedSubview(bottom)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            titleLabel.widthAnchor.constraint(equalToConstant: 456),
            itemLabel.widthAnchor.constraint(equalToConstant: 456),
            destinationLabel.widthAnchor.constraint(equalToConstant: 456),
            progressIndicator.widthAnchor.constraint(equalToConstant: 456),
            bottom.widthAnchor.constraint(equalToConstant: 456)
        ])
        return root
    }

    private func refreshProgress() {
        let snapshot = task.snapshot()
        if snapshot.isCancelled {
            itemLabel.stringValue = L10n.text("Cancelling") + "…"
            cancelButton.isEnabled = false
            pauseButton.isEnabled = false
        } else if snapshot.isPaused {
            itemLabel.stringValue = L10n.text("Paused")
            pauseButton.title = L10n.text("Resume")
        } else if !snapshot.hasStarted {
            itemLabel.stringValue = L10n.text("Queued")
            pauseButton.title = L10n.text("Pause")
        } else if snapshot.currentItem.isEmpty {
            itemLabel.stringValue = L10n.text("Calculating size") + "…"
            pauseButton.title = L10n.text("Pause")
        } else {
            itemLabel.stringValue = task.kind.currentItemPrefix + ": " + snapshot.currentItem
            pauseButton.title = L10n.text("Pause")
        }

        guard snapshot.isPrepared else {
            if !progressIndicator.isIndeterminate {
                progressIndicator.isIndeterminate = true
                progressIndicator.startAnimation(nil)
            }
            byteLabel.stringValue = L10n.text("Preparing") + "…"
            return
        }

        if progressIndicator.isIndeterminate {
            progressIndicator.stopAnimation(nil)
            progressIndicator.isIndeterminate = false
            progressIndicator.minValue = 0
            progressIndicator.maxValue = 1
        }
        progressIndicator.doubleValue = snapshot.fractionCompleted
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        let completed = formatter.string(fromByteCount: snapshot.completedBytes)
        let total = formatter.string(fromByteCount: snapshot.totalBytes)
        byteLabel.stringValue = "\(Int(snapshot.fractionCompleted * 100))% · \(completed) / \(total)"
    }

    @objc private func cancelTransfer(_ sender: Any?) {
        task.cancel()
        cancelButton.isEnabled = false
        refreshProgress()
    }

    @objc private func togglePause(_ sender: Any?) {
        if task.snapshot().isPaused { task.resume() }
        else { task.pause() }
        refreshProgress()
    }
}

final class FileOperationManager {
    static let shared = FileOperationManager()

    static var hasPendingWrites: Bool {
        shared.hasActiveOperations || ArchiveOperationManager.shared.hasActiveOperations
    }

    private var activeControllers: [UUID: FileOperationProgressWindowController] = [:]
    private var pendingMutations = 0
    var hasActiveOperations: Bool { !activeControllers.isEmpty || pendingMutations > 0 }
    private let transferQueue = DispatchQueue(label: "app.macexplorer.file-transfers", qos: .userInitiated)

    private init() {}

    /// Runs non-copy mutations (Trash, Undo, Redo) in the same lane as file
    /// transfers. This prevents a queued undo from racing an active paste over
    /// the same paths while keeping all filesystem work off AppKit's thread.
    func performSerializedMutation<Value>(
        _ operation: @escaping () throws -> Value,
        completion: @escaping (Result<Value, Error>) -> Void
    ) {
        pendingMutations += 1
        transferQueue.async {
            let result = Result { try operation() }
            DispatchQueue.main.async {
                self.pendingMutations -= 1
                completion(result)
            }
        }
    }

    func startTransfer(
        kind: FileTransferKind,
        sources: [URL],
        destination: URL,
        conflictPolicy: FileConflictPolicy = .keepBoth,
        approvedReplacements: [String: FileEntryRevision]? = nil,
        parentWindow: NSWindow?,
        completion: @escaping (Result<FileTransferResult, Error>) -> Void
    ) {
        guard !sources.isEmpty else { return }
        let task = FileTransferTask(
            kind: kind,
            sources: sources,
            destinationDirectory: destination,
            conflictPolicy: conflictPolicy,
            approvedReplacements: approvedReplacements
        )
        let controller = FileOperationProgressWindowController(task: task, parentWindow: parentWindow)
        activeControllers[task.id] = controller

        // Fast file operations should feel instantaneous. Showing a panel for every
        // tiny copy adds window/layout work and previously imposed a fixed delay even
        // after the filesystem operation had completed.
        let progressDelay = 0.25
        let showProgressWorkItem = DispatchWorkItem { [weak self, weak controller] in
            guard let self, let controller,
                  self.activeControllers[task.id] === controller else { return }
            controller.showProgress()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + progressDelay, execute: showProgressWorkItem)

        // Serializing transfers prevents several large copies from seeking the
        // same disk at once. Queued tasks remain cancellable through their
        // progress window and tiny operations still avoid showing that window.
        transferQueue.async { [weak self] in
            let result = Result { try task.run() }
            DispatchQueue.main.async {
                guard let self else { return }
                showProgressWorkItem.cancel()
                controller.finish()
                self.activeControllers.removeValue(forKey: task.id)
                completion(result)
            }
        }
    }
}
