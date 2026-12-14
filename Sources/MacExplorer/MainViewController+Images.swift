import AppKit

extension MainViewController {
    @objc func rotateImagesLeft(_ sender: Any?) { rotateSelectedImages(clockwise: false) }
    @objc func rotateImagesRight(_ sender: Any?) { rotateSelectedImages(clockwise: true) }

    private func rotateSelectedImages(clockwise: Bool) {
        let urls = selectedImageURLs
        guard !urls.isEmpty else { return }
        runImageQuickAction {
            for url in urls { try ImageQuickActionService.shared.rotate(url, clockwise: clockwise) }
            return urls.first
        }
    }

    @objc func markupImage(_ sender: Any?) {
        guard let url = selectedImageURLs.first else { return }
        guard let preview = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview") else {
            NSWorkspace.shared.open(url)
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([url], withApplicationAt: preview, configuration: configuration) { [weak self] _, error in
            if let error { DispatchQueue.main.async { self?.present(error: error) } }
        }
    }

    @objc func createPDFFromImages(_ sender: Any?) {
        let urls = selectedImageURLs
        guard !urls.isEmpty else { return }
        let parent = urls[0].deletingLastPathComponent()
        let preferredName = urls.count == 1
            ? urls[0].deletingPathExtension().lastPathComponent + ".pdf"
            : L10n.text("Images.pdf")
        runImageQuickAction {
            let url = FileSystemService.shared.uniqueDestination(named: preferredName, in: parent, preservingExtension: true)
            try ImageQuickActionService.shared.createPDF(from: urls, at: url)
            return url
        }
    }

    @objc func convertImages(_ sender: Any?) {
        let urls = selectedImageURLs
        guard !urls.isEmpty else { return }

        let formats = ImageConversionFormat.allCases
        let sizes = ImageConversionSize.allCases
        let formatPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        formatPopup.addItems(withTitles: formats.map(\.title))
        let sizePopup = NSPopUpButton(frame: .zero, pullsDown: false)
        sizePopup.addItems(withTitles: sizes.map(\.title))
        let metadata = NSButton(checkboxWithTitle: L10n.text("Preserve Metadata"), target: nil, action: nil)
        metadata.state = .on
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: L10n.text("Format")), formatPopup],
            [NSTextField(labelWithString: L10n.text("Image Size")), sizePopup]
        ])
        grid.columnSpacing = 12
        grid.rowSpacing = 8
        let accessory = NSStackView(views: [grid, metadata])
        accessory.orientation = .vertical
        accessory.alignment = .leading
        accessory.spacing = 10
        accessory.frame = NSRect(x: 0, y: 0, width: 330, height: 82)

        let alert = NSAlert()
        alert.messageText = L10n.text("Convert Image")
        alert.informativeText = urls.count == 1
            ? urls[0].lastPathComponent
            : String(format: L10n.text("%d images selected"), urls.count)
        alert.addButton(withTitle: L10n.text("Convert"))
        alert.addButton(withTitle: L10n.text("Cancel"))
        alert.accessoryView = accessory

        let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            let format = formats[max(0, formatPopup.indexOfSelectedItem)]
            let size = sizes[max(0, sizePopup.indexOfSelectedItem)]
            let preserveMetadata = metadata.state == .on
            self.writeDerivedImages(urls, suffix: "." + format.pathExtension) { url, destination in
                try ImageQuickActionService.shared.convert(
                    url,
                    to: destination,
                    format: format,
                    size: size,
                    preserveMetadata: preserveMetadata
                )
            }
        }
        if let window = view.window { alert.beginSheetModal(for: window, completionHandler: completion) }
        else { completion(alert.runModal()) }
    }

    @objc func removeImageBackgrounds(_ sender: Any?) {
        let urls = selectedImageURLs
        guard !urls.isEmpty else { return }
        writeDerivedImages(urls, suffix: L10n.text(" Background Removed") + ".png") { url, destination in
            try ImageQuickActionService.shared.removeBackground(from: url, to: destination)
        }
    }

    private func writeDerivedImages(
        _ urls: [URL],
        suffix: String,
        write: @escaping (URL, URL) throws -> Void
    ) {
        runImageQuickAction {
            var firstDestination: URL?
            for url in urls {
                let name = url.deletingPathExtension().lastPathComponent + suffix
                let destination = FileSystemService.shared.uniqueDestination(
                    named: name, in: url.deletingLastPathComponent(), preservingExtension: true
                )
                try write(url, destination)
                if firstDestination == nil { firstDestination = destination }
            }
            return firstDestination
        }
    }

    @objc func customizeQuickActions(_ sender: Any?) {
        let candidates = [
            "x-apple.systempreferences:com.apple.ExtensionsPreferences?QuickActions",
            "x-apple.systempreferences:com.apple.ExtensionsPreferences"
        ]
        for candidate in candidates {
            if let url = URL(string: candidate), NSWorkspace.shared.open(url) { return }
        }
    }
}
