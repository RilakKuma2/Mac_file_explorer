import Foundation

struct FolderSizeMeasurement {
    let bytes: Int64
    let incomplete: Bool

    func display(using formatter: ByteCountFormatter) -> String {
        if incomplete && bytes == 0 { return L10n.text("Incomplete scan") }
        return (incomplete ? "≥ " : "") + formatter.string(fromByteCount: bytes)
    }
}

enum FolderSizeCalculator {
    static func logicalSize(
        of folderURL: URL,
        isCancelled: @escaping () -> Bool = { false }
    ) -> Int64? {
        guard let result = measure(of: folderURL, isCancelled: isCancelled), !result.incomplete else { return nil }
        return result.bytes
    }

    static func measure(
        of folderURL: URL,
        isCancelled: @escaping () -> Bool = { false }
    ) -> FolderSizeMeasurement? {
        guard !isCancelled() else { return nil }
        var incomplete = false
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .totalFileSizeKey
        ]
        guard let enumerator = FileManager.default.enumerator(
            at: folderURL,
            includingPropertiesForKeys: Array(keys),
            options: [],
            errorHandler: { _, _ in incomplete = true; return !isCancelled() }
        ) else { return nil }

        var total: Int64 = 0
        for case let childURL as URL in enumerator {
            if isCancelled() { return nil }
            guard let values = try? childURL.resourceValues(forKeys: keys) else {
                incomplete = true
                continue
            }
            if values.isSymbolicLink == true {
                if values.isDirectory == true { enumerator.skipDescendants() }
                continue
            }
            if values.isDirectory == true { continue }

            guard let bytes = values.totalFileSize ?? values.fileSize else {
                incomplete = true
                continue
            }
            let size = Int64(bytes)
            let (sum, overflow) = total.addingReportingOverflow(size)
            if overflow { incomplete = true }
            total = overflow ? Int64.max : sum
        }
        guard !isCancelled() else { return nil }
        return FolderSizeMeasurement(bytes: total, incomplete: incomplete)
    }
}

final class FolderSizeOperation: Operation, @unchecked Sendable {
    private let folderURL: URL
    private let completion: (FolderSizeMeasurement?) -> Void

    init(folderURL: URL, completion: @escaping (FolderSizeMeasurement?) -> Void) {
        self.folderURL = folderURL
        self.completion = completion
        super.init()
    }

    override func main() {
        guard !isCancelled else { return }
        let size = FolderSizeCalculator.measure(of: folderURL) { [weak self] in
            self?.isCancelled ?? true
        }
        guard !isCancelled else { return }
        completion(size)
    }
}
