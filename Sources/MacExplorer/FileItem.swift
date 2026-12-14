import Foundation
import UniformTypeIdentifiers

/// Resolution is shared across list, icon and selection copies. The cache
/// never participates in equality or hashing, even after a background prefetch.
private final class DeferredFileType: Hashable {
    private let url: URL
    private let lock = NSLock()
    private var cached: URLResourceValues?

    init(url: URL) { self.url = url }

    var values: URLResourceValues {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        let resolved = (try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey, .contentTypeKey]))
            ?? URLResourceValues()
        cached = resolved
        return resolved
    }

    static func == (lhs: DeferredFileType, rhs: DeferredFileType) -> Bool { lhs.url == rhs.url }
    func hash(into hasher: inout Hasher) { hasher.combine(url) }
}

struct FileItem: Hashable {
    let url: URL
    let pathKey: String
    let name: String
    let isDirectory: Bool
    let isPackage: Bool
    let isHidden: Bool
    let isSymbolicLink: Bool
    let isOnLocalVolume: Bool
    let modifiedAt: Date?
    let byteCount: Int64?
    private let initialKind: String?
    private let initialType: UTType?
    private let deferredType: DeferredFileType?
    var kind: String {
        initialKind ?? deferredType?.values.localizedTypeDescription ?? L10n.text(isDirectory ? "Folder" : "File")
    }
    var contentType: UTType? { initialType ?? deferredType?.values.contentType }
    private(set) var tagNames: [String]
    private(set) var labelNumber: Int

    init(
        url: URL,
        resourceValues: URLResourceValues,
        volumeIsLocalOverride: Bool? = nil,
        deferTypeLookup: Bool = false
    ) {
        self.url = url
        self.pathKey = url.standardizedFileURL.path
        self.name = resourceValues.localizedName ?? FileManager.default.displayName(atPath: url.path)
        self.isDirectory = resourceValues.isDirectory ?? false
        self.isPackage = resourceValues.isPackage ?? false
        self.isHidden = resourceValues.isHidden ?? false
        self.isSymbolicLink = resourceValues.isSymbolicLink ?? false
        self.isOnLocalVolume = volumeIsLocalOverride ?? resourceValues.volumeIsLocal ?? false
        self.modifiedAt = resourceValues.contentModificationDate
        self.byteCount = resourceValues.fileSize.map(Int64.init)
        self.initialKind = resourceValues.localizedTypeDescription
        self.initialType = resourceValues.contentType
        self.deferredType = deferTypeLookup ? DeferredFileType(url: url) : nil
        self.tagNames = resourceValues.tagNames ?? []
        self.labelNumber = resourceValues.labelNumber ?? 0
    }

    /// Local filters, recursive search and image actions must agree on type.
    var isImage: Bool {
        guard !isDirectory else { return false }
        if let type = contentType, !type.isDynamic { return type.conforms(to: .image) }
        return UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    }

    // Recognize common office formats even without an application registering a UTType.
    static let documentExtensions: Set<String> = [
        "txt", "rtf", "pdf", "doc", "docx", "pages", "md", "csv", "xls", "xlsx",
        "hwp", "hwpx", "ppt", "pptx", "key", "numbers", "odt", "ods", "odp"
    ]

    var isDocument: Bool {
        (!isDirectory || isPackage) && Self.documentExtensions.contains(url.pathExtension.lowercased())
    }

    var isExtractableArchive: Bool {
        ArchiveService.canExtract(url)
    }

    func replacingTagMetadata(tagNames: [String], labelNumber: Int) -> FileItem {
        var copy = self
        copy.tagNames = tagNames
        copy.labelNumber = labelNumber
        return copy
    }
}

enum FileSortKey: Int, CaseIterable, Codable {
    case name
    case modifiedAt
    case kind
    case size
}

struct PreparedDirectory {
    let items: [FileItem]
    let sort: FileSortDescriptor
}

struct FileSortDescriptor: Equatable {
    var key: FileSortKey = .name
    var ascending = true

    func sort(_ items: [FileItem]) -> [FileItem] {
        items.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory
            }

            let comparison: ComparisonResult
            switch key {
            case .name:
                comparison = lhs.name.localizedStandardCompare(rhs.name)
            case .modifiedAt:
                comparison = compare(lhs.modifiedAt, rhs.modifiedAt)
            case .kind:
                comparison = lhs.kind.localizedStandardCompare(rhs.kind)
            case .size:
                comparison = compare(lhs.byteCount, rhs.byteCount)
            }

            if comparison == .orderedSame {
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            return ascending ? comparison == .orderedAscending : comparison == .orderedDescending
        }
    }

    private func compare<T: Comparable>(_ lhs: T?, _ rhs: T?) -> ComparisonResult {
        switch (lhs, rhs) {
        case let (left?, right?) where left < right:
            return .orderedAscending
        case let (left?, right?) where left > right:
            return .orderedDescending
        case (nil, .some):
            return .orderedAscending
        case (.some, nil):
            return .orderedDescending
        default:
            return .orderedSame
        }
    }
}
