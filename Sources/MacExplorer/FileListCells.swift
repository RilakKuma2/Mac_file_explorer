import AppKit

private final class FileGroupDisclosureControl: NSControl {
    let disclosureImageView = NSImageView()
    let titleLabel = NSTextField(labelWithString: "")
    private var isExpanded = true
    private var onToggle: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        disclosureImageView.translatesAutoresizingMaskIntoConstraints = false
        disclosureImageView.contentTintColor = .secondaryLabelColor
        disclosureImageView.imageScaling = .scaleProportionallyDown
        addSubview(disclosureImageView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        addSubview(titleLabel)

        NSLayoutConstraint.activate([
            disclosureImageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            disclosureImageView.centerYAnchor.constraint(equalTo: centerYAnchor),
            disclosureImageView.widthAnchor.constraint(equalToConstant: 13),
            disclosureImageView.heightAnchor.constraint(equalToConstant: 13),
            titleLabel.leadingAnchor.constraint(equalTo: disclosureImageView.trailingAnchor, constant: 5),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.disclosureTriangle)
        setAccessibilityHelp(L10n.text("Date groups"))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(title: String, collapsed: Bool, onToggle: @escaping () -> Void) {
        titleLabel.stringValue = title
        isExpanded = !collapsed
        self.onToggle = onToggle
        disclosureImageView.image = NSImage(
            systemSymbolName: collapsed ? "chevron.right" : "chevron.down",
            accessibilityDescription: title
        )
        setAccessibilityLabel(title)
        setAccessibilityExpanded(isExpanded)
        setAccessibilityValue(isExpanded as NSNumber)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        performToggle()
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            super.keyDown(with: event)
            return
        }

        switch event.keyCode {
        case 36, 49, 76: // Return, Space, keypad Enter
            performToggle()
        case 123 where isExpanded: // Left collapses
            performToggle()
        case 124 where !isExpanded: // Right expands
            performToggle()
        default:
            super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        performToggle()
        return true
    }

    private func performToggle() {
        onToggle?()
    }
}

final class FileGroupTableCellView: NSTableCellView {
    private let disclosureControl = FileGroupDisclosureControl()

    func configure(title: String, collapsed: Bool, onToggle: @escaping () -> Void) {
        disclosureControl.configure(title: title, collapsed: collapsed, onToggle: onToggle)
    }

    func focusDisclosure() {
        window?.makeFirstResponder(disclosureControl)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        disclosureControl.translatesAutoresizingMaskIntoConstraints = false
        addSubview(disclosureControl)
        textField = disclosureControl.titleLabel
        imageView = disclosureControl.disclosureImageView
        setAccessibilityElement(false)
        NSLayoutConstraint.activate([
            disclosureControl.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            disclosureControl.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -5),
            disclosureControl.topAnchor.constraint(equalTo: topAnchor),
            disclosureControl.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

final class FileGroupHeaderView: NSView {
    static let identifier = NSUserInterfaceItemIdentifier("FileGroupHeaderView")
    private let disclosureControl = FileGroupDisclosureControl()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        disclosureControl.translatesAutoresizingMaskIntoConstraints = false
        addSubview(disclosureControl)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        NSLayoutConstraint.activate([
            disclosureControl.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            disclosureControl.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            disclosureControl.topAnchor.constraint(equalTo: topAnchor),
            disclosureControl.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(title: String, collapsed: Bool, onToggle: @escaping () -> Void) {
        setAccessibilityLabel(title)
        setAccessibilityChildren([disclosureControl])
        disclosureControl.configure(title: title, collapsed: collapsed, onToggle: onToggle)
    }

    func focusDisclosure() {
        window?.makeFirstResponder(disclosureControl)
    }
}

final class FileCollectionItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("FileCollectionItem")

    private let background = NSView()
    private let iconSelectionView = NSView()
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(wrappingLabelWithString: "")
    private let tagDotsView = FinderTagDotsView()
    private var iconWidthConstraint: NSLayoutConstraint?
    private var iconHeightConstraint: NSLayoutConstraint?
    private var representedURL: URL?
    private var representedItem: FileItem?
    private var requestedIconSize: CGFloat = 48
    private var thumbnailRequested = false
    private var thumbnailRequest: ThumbnailRequestToken?
    private var usesDesktopAppearance = false

    override var isSelected: Bool {
        didSet { updateSelectionAppearance() }
    }

    override func loadView() {
        let root = NSView()
        background.translatesAutoresizingMaskIntoConstraints = false
        background.wantsLayer = true
        background.layer?.cornerRadius = 7
        root.addSubview(background)

        iconSelectionView.translatesAutoresizingMaskIntoConstraints = false
        iconSelectionView.wantsLayer = true
        iconSelectionView.layer?.cornerRadius = 4
        iconSelectionView.isHidden = true
        background.addSubview(iconSelectionView)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown
        background.addSubview(iconView)
        imageView = iconView

        tagDotsView.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(tagDotsView)

        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.alignment = .center
        nameLabel.font = .systemFont(ofSize: 12)
        nameLabel.maximumNumberOfLines = 2
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.wantsLayer = true
        nameLabel.layer?.cornerRadius = 3
        nameLabel.setContentHuggingPriority(.required, for: .horizontal)
        background.addSubview(nameLabel)
        textField = nameLabel

        iconWidthConstraint = iconView.widthAnchor.constraint(equalToConstant: 48)
        iconHeightConstraint = iconView.heightAnchor.constraint(equalToConstant: 48)
        NSLayoutConstraint.activate([
            background.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 2),
            background.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -2),
            background.topAnchor.constraint(equalTo: root.topAnchor, constant: 2),
            background.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -2),
            iconView.centerXAnchor.constraint(equalTo: background.centerXAnchor),
            iconView.topAnchor.constraint(equalTo: background.topAnchor, constant: 8),
            iconWidthConstraint!,
            iconHeightConstraint!,
            iconSelectionView.leadingAnchor.constraint(equalTo: iconView.leadingAnchor, constant: -6),
            iconSelectionView.trailingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            iconSelectionView.topAnchor.constraint(equalTo: iconView.topAnchor, constant: -5),
            iconSelectionView.bottomAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 5),
            tagDotsView.trailingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 3),
            tagDotsView.bottomAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 3),
            nameLabel.centerXAnchor.constraint(equalTo: background.centerXAnchor),
            nameLabel.leadingAnchor.constraint(greaterThanOrEqualTo: background.leadingAnchor, constant: 4),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: background.trailingAnchor, constant: -4),
            nameLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 4),
            nameLabel.bottomAnchor.constraint(lessThanOrEqualTo: background.bottomAnchor, constant: -4)
        ])
        view = root
    }

    func configure(
        item: FileItem,
        iconSize: CGFloat,
        displayName: String? = nil,
        desktopAppearance: Bool = false,
        isCut: Bool = false
    ) {
        cancelThumbnailRequest()
        representedURL = item.url
        representedItem = item
        usesDesktopAppearance = desktopAppearance
        requestedIconSize = iconSize
        thumbnailRequested = false
        iconWidthConstraint?.constant = iconSize
        iconHeightConstraint?.constant = iconSize
        iconView.image = FileIconProvider.shared.icon(for: item)
        tagDotsView.setColors(FinderTagPalette.colors(for: item))
        nameLabel.stringValue = displayName ?? item.name
        iconView.alphaValue = isCut ? 0.42 : 1
        tagDotsView.alphaValue = isCut ? 0.42 : 1
        nameLabel.alphaValue = isCut ? 0.52 : 1
        applyLabelAppearance()
        updateSelectionAppearance()
        view.toolTip = item.url.path
    }

    private func applyLabelAppearance() {
        guard !nameLabel.isEditable else { return }
        if usesDesktopAppearance {
            nameLabel.textColor = .white
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.92)
            shadow.shadowBlurRadius = 2
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            nameLabel.shadow = shadow
        } else {
            nameLabel.textColor = .labelColor
            nameLabel.shadow = nil
        }
    }

    private func updateSelectionAppearance() {
        guard isViewLoaded else { return }
        if usesDesktopAppearance {
            background.layer?.backgroundColor = NSColor.clear.cgColor
            iconSelectionView.isHidden = !isSelected
            iconSelectionView.layer?.backgroundColor = isSelected
                ? NSColor.black.withAlphaComponent(0.22).cgColor
                : NSColor.clear.cgColor
            iconSelectionView.layer?.borderWidth = isSelected ? 1 : 0
            iconSelectionView.layer?.borderColor = NSColor.white.withAlphaComponent(0.58).cgColor
            nameLabel.drawsBackground = isSelected && !nameLabel.isEditable
            nameLabel.backgroundColor = isSelected ? .selectedContentBackgroundColor : .clear
            nameLabel.textColor = .white
            if isSelected { nameLabel.shadow = nil }
            else { applyLabelAppearance() }
        } else {
            iconSelectionView.isHidden = true
            nameLabel.drawsBackground = false
            background.layer?.backgroundColor = isSelected
                ? NSColor.selectedContentBackgroundColor.withAlphaComponent(0.22).cgColor
                : NSColor.clear.cgColor
        }
    }

    func loadThumbnailIfNeeded() {
        guard let item = representedItem, !thumbnailRequested else { return }
        thumbnailRequested = true
        let size = requestedIconSize
        thumbnailRequest = FileIconProvider.shared.requestThumbnail(for: item, size: CGSize(width: size, height: size)) { [weak self] image in
            guard let self,
                  self.representedURL == item.url,
                  self.requestedIconSize == size,
                  let image else { return }
            self.iconView.image = image
        }
    }

    func cancelThumbnailRequest() {
        thumbnailRequest?.cancel()
        thumbnailRequest = nil
        thumbnailRequested = false
    }

    func updateTagMetadata(_ item: FileItem) {
        guard representedURL == item.url else { return }
        representedItem = item
        tagDotsView.setColors(FinderTagPalette.colors(for: item))
    }

    func beginRenaming(delegate: NSTextFieldDelegate, text: String) -> NSTextField {
        nameLabel.delegate = delegate
        nameLabel.stringValue = text
        nameLabel.isEditable = true
        nameLabel.isSelectable = true
        nameLabel.isBezeled = true
        nameLabel.bezelStyle = .squareBezel
        nameLabel.drawsBackground = true
        nameLabel.backgroundColor = .textBackgroundColor
        nameLabel.textColor = .textColor
        nameLabel.usesSingleLineMode = true
        nameLabel.maximumNumberOfLines = 1
        nameLabel.focusRingType = .exterior
        nameLabel.wantsLayer = true
        nameLabel.layer?.cornerRadius = 0
        nameLabel.layer?.borderWidth = 0
        nameLabel.layer?.borderColor = NSColor.controlAccentColor.cgColor
        nameLabel.layer?.shadowColor = NSColor.black.cgColor
        nameLabel.layer?.shadowOpacity = 0
        nameLabel.layer?.shadowRadius = 2
        nameLabel.layer?.shadowOffset = NSSize(width: 0, height: -1)
        return nameLabel
    }

    func finishRenaming(displayName: String) {
        nameLabel.delegate = nil
        nameLabel.stringValue = displayName
        nameLabel.isEditable = false
        nameLabel.isSelectable = false
        nameLabel.isBezeled = false
        nameLabel.drawsBackground = false
        nameLabel.backgroundColor = .clear
        applyLabelAppearance()
        nameLabel.usesSingleLineMode = false
        nameLabel.maximumNumberOfLines = 2
        nameLabel.focusRingType = .default
        nameLabel.layer?.borderWidth = 0
        nameLabel.layer?.shadowOpacity = 0
        updateSelectionAppearance()
    }

    func nameLabelContains(windowPoint: NSPoint) -> Bool {
        guard nameLabel.window != nil else { return false }
        return nameLabel.bounds.contains(nameLabel.convert(windowPoint, from: nil))
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancelThumbnailRequest()
        nameLabel.delegate = nil
        nameLabel.isEditable = false
        nameLabel.isSelectable = false
        nameLabel.isBezeled = false
        nameLabel.drawsBackground = false
        nameLabel.backgroundColor = .clear
        nameLabel.textColor = .labelColor
        nameLabel.shadow = nil
        nameLabel.usesSingleLineMode = false
        nameLabel.maximumNumberOfLines = 2
        nameLabel.focusRingType = .default
        nameLabel.layer?.borderWidth = 0
        nameLabel.layer?.shadowOpacity = 0
        representedURL = nil
        representedItem = nil
        usesDesktopAppearance = false
        iconSelectionView.isHidden = true
        thumbnailRequested = false
        iconView.image = nil
        tagDotsView.setColors([])
    }
}

final class FileNameTableCell: NSTableCellView {
    let locationLabel = NSTextField(labelWithString: "")
    var representedURL: URL?
    let tagDotsView = FinderTagDotsView()
    private var thumbnailRequest: ThumbnailRequestToken?

    func loadThumbnail(for item: FileItem) {
        cancelThumbnailRequest()
        thumbnailRequest = FileIconProvider.shared.requestThumbnail(
            for: item,
            size: CGSize(width: 40, height: 40)
        ) { [weak self] image in
            guard let self, self.representedURL == item.url, let image else { return }
            self.imageView?.image = image
        }
    }

    func cancelThumbnailRequest() {
        thumbnailRequest?.cancel()
        thumbnailRequest = nil
    }

    func beginRenaming(delegate: NSTextFieldDelegate, text: String) -> NSTextField? {
        guard let textField else { return nil }
        textField.delegate = delegate
        textField.stringValue = text
        textField.isEditable = true
        textField.isSelectable = true
        textField.isBezeled = true
        textField.bezelStyle = .squareBezel
        textField.drawsBackground = true
        textField.backgroundColor = .textBackgroundColor
        textField.textColor = .textColor
        textField.usesSingleLineMode = true
        textField.focusRingType = .exterior
        textField.wantsLayer = true
        textField.layer?.cornerRadius = 0
        textField.layer?.borderWidth = 0
        textField.layer?.borderColor = NSColor.controlAccentColor.cgColor
        textField.layer?.shadowColor = NSColor.black.cgColor
        textField.layer?.shadowOpacity = 0
        textField.layer?.shadowRadius = 2
        textField.layer?.shadowOffset = NSSize(width: 0, height: -1)
        return textField
    }

    func finishRenaming(displayName: String) {
        textField?.delegate = nil
        textField?.stringValue = displayName
        textField?.isEditable = false
        textField?.isSelectable = false
        textField?.isBezeled = false
        textField?.drawsBackground = false
        textField?.backgroundColor = .clear
        textField?.textColor = .labelColor
        textField?.usesSingleLineMode = false
        textField?.focusRingType = .default
        textField?.layer?.borderWidth = 0
        textField?.layer?.shadowOpacity = 0
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancelThumbnailRequest()
        textField?.delegate = nil
        textField?.isEditable = false
        textField?.isSelectable = false
        textField?.isBezeled = false
        textField?.drawsBackground = false
        textField?.backgroundColor = .clear
        textField?.textColor = .labelColor
        textField?.usesSingleLineMode = false
        textField?.focusRingType = .default
        textField?.layer?.borderWidth = 0
        textField?.layer?.shadowOpacity = 0
        representedURL = nil
        imageView?.image = nil
        tagDotsView.setColors([])
    }
}
