import AppKit

final class BatchRenameAccessoryView: NSView, NSTextFieldDelegate {
    private let preview = FilePreviewTable(headings: [L10n.text("Name"), L10n.text("New name")], height: 140)
    private let feedback = NSTextField(labelWithString: "")
    private weak var applyButton: NSButton?
    private var items: [FileItem] = []
    private var check: Task<Void, Never>?
    private(set) var validatedNames: [String]?

    private enum Mode: Int {
        case replace
        case add
        case format
    }

    private let modePopup = NSPopUpButton()
    private let primaryLabel = NSTextField(labelWithString: "")
    private let primaryField = NSTextField()
    private let secondaryLabel = NSTextField(labelWithString: "")
    private let secondaryField = NSTextField()
    private let positionLabel = NSTextField(labelWithString: L10n.text("Position"))
    private let positionPopup = NSPopUpButton()
    private let startLabel = NSTextField(labelWithString: L10n.text("Start numbers at"))
    private let startField = NSTextField(string: "1")
    private let secondaryRow = NSStackView()
    private let positionRow = NSStackView()
    private let startRow = NSStackView()

    override init(frame frameRect: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: 520, height: 340))

        modePopup.addItems(withTitles: [
            L10n.text("Replace Text"),
            L10n.text("Add Text"),
            L10n.text("Name and number")
        ])
        modePopup.target = self
        modePopup.action = #selector(updateMode(_:))
        positionPopup.addItems(withTitles: [L10n.text("After name"), L10n.text("Before name")])

        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        addSubview(stack)
        stack.addArrangedSubview(makeRow(label: NSTextField(labelWithString: L10n.text("Rename method")), control: modePopup))
        stack.addArrangedSubview(makeRow(label: primaryLabel, control: primaryField))

        configure(row: secondaryRow, label: secondaryLabel, control: secondaryField)
        configure(row: positionRow, label: positionLabel, control: positionPopup)
        configure(row: startRow, label: startLabel, control: startField)
        stack.addArrangedSubview(secondaryRow)
        stack.addArrangedSubview(positionRow)
        stack.addArrangedSubview(startRow)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            primaryField.widthAnchor.constraint(equalToConstant: 270),
            secondaryField.widthAnchor.constraint(equalToConstant: 270),
            positionPopup.widthAnchor.constraint(equalToConstant: 170),
            startField.widthAnchor.constraint(equalToConstant: 90)
        ])
        for field in [primaryField, secondaryField, startField] { field.delegate = self }
        positionPopup.target = self
        positionPopup.action = #selector(refreshPreview)
        preview.frame.origin = .zero
        addSubview(preview)
        feedback.frame = NSRect(x: 0, y: 143, width: 520, height: 25)
        feedback.lineBreakMode = .byTruncatingTail
        addSubview(feedback)
        updateMode(nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(items: [FileItem], applyButton: NSButton) {
        self.items = items
        self.applyButton = applyButton
        refreshPreview()
    }

    deinit { check?.cancel() }

    func controlTextDidChange(_ notification: Notification) { refreshPreview() }

    static func startingNumber(_ text: String, count: Int) throws -> Int {
        guard let start = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              !start.addingReportingOverflow(max(0, count - 1)).overflow else {
            throw FileSystemServiceError.invalidName
        }
        return start
    }

    private func showFeedback(_ text: String, error: Bool = true) {
        feedback.textColor = error ? .systemRed : .secondaryLabelColor
        feedback.stringValue = text
        feedback.toolTip = text
    }

    @objc private func refreshPreview() {
        guard !items.isEmpty else { return }
        check?.cancel()
        validatedNames = nil
        applyButton?.isEnabled = false
        do {
            let names = try proposedNames(for: items).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard names.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") && !$0.contains("\0") }) else {
                throw FileSystemServiceError.invalidName
            }
            let urls = items.map(\.url)
            preview.display(count: names.count) { row, column in
                column == 0 ? urls[row].lastPathComponent : names[row]
            }
            guard zip(urls, names).contains(where: { $0.lastPathComponent != $1 }) else {
                showFeedback(L10n.text("No changes"), error: false)
                return
            }
            showFeedback(L10n.text("Checking names…"), error: false)
            check = Task.detached(priority: .userInitiated) { [weak self] in
                do { try await Task.sleep(nanoseconds: 140_000_000) } catch { return }
                let result = Result {
                    return try FileSystemService.renameConflictCount(zip(urls, names).map {
                        ($0, $0.deletingLastPathComponent().appendingPathComponent($1))
                    })
                }
                await MainActor.run { [weak self] in
                    guard let self, !Task.isCancelled else { return }
                    switch result {
                    case .success(0):
                        self.validatedNames = names
                        self.applyButton?.isEnabled = true
                        self.showFeedback("", error: false)
                    case .success(let count):
                        self.showFeedback(String(format: L10n.text("%d item name conflicts"), count))
                    case .failure(let error): self.showFeedback(error.localizedDescription)
                    }
                }
            }
        } catch {
            preview.display(count: 0) { _, _ in "" }
            let invalidNumber = modePopup.indexOfSelectedItem == Mode.format.rawValue
                && (try? Self.startingNumber(startField.stringValue, count: items.count)) == nil
            showFeedback(invalidNumber ? L10n.text("Enter a valid starting number.") : error.localizedDescription)
        }
    }

    func proposedNames(for items: [FileItem]) throws -> [String] {
        guard let mode = Mode(rawValue: modePopup.indexOfSelectedItem) else { throw FileSystemServiceError.invalidName }
        let primary = primaryField.stringValue
        let secondary = secondaryField.stringValue
        let before = positionPopup.indexOfSelectedItem == 1
        let start = mode == .format ? try Self.startingNumber(startField.stringValue, count: items.count) : 1
        if mode != .format, primary.isEmpty { throw FileSystemServiceError.invalidName }
        if mode == .format, primary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw FileSystemServiceError.invalidName
        }

        return items.enumerated().map { offset, item in
            let fileExtension = item.isDirectory ? "" : item.url.pathExtension
            let stem = fileExtension.isEmpty
                ? item.url.lastPathComponent
                : item.url.deletingPathExtension().lastPathComponent
            let renamedStem: String
            switch mode {
            case .replace:
                renamedStem = stem.replacingOccurrences(of: primary, with: secondary)
            case .add:
                renamedStem = before ? primary + stem : stem + primary
            case .format:
                let number = start + offset
                renamedStem = before ? "\(number) \(primary)" : "\(primary) \(number)"
            }
            return fileExtension.isEmpty ? renamedStem : "\(renamedStem).\(fileExtension)"
        }
    }

    @objc private func updateMode(_ sender: Any?) {
        defer { refreshPreview() }
        let mode = Mode(rawValue: modePopup.indexOfSelectedItem) ?? .replace
        switch mode {
        case .replace:
            primaryLabel.stringValue = L10n.text("Find")
            secondaryLabel.stringValue = L10n.text("Replace with")
            secondaryRow.isHidden = false
            positionRow.isHidden = true
            startRow.isHidden = true
        case .add:
            primaryLabel.stringValue = L10n.text("Text")
            secondaryRow.isHidden = true
            positionRow.isHidden = false
            startRow.isHidden = true
        case .format:
            primaryLabel.stringValue = L10n.text("Custom format")
            secondaryRow.isHidden = true
            positionRow.isHidden = false
            startRow.isHidden = false
        }
    }

    private func makeRow(label: NSTextField, control: NSView) -> NSStackView {
        let row = NSStackView()
        configure(row: row, label: label, control: control)
        return row
    }

    private func configure(row: NSStackView, label: NSTextField, control: NSView) {
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        label.alignment = .right
        label.widthAnchor.constraint(equalToConstant: 130).isActive = true
        row.addArrangedSubview(label)
        row.addArrangedSubview(control)
    }
}
