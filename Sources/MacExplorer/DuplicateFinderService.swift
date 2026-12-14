import Foundation

struct DuplicateFileGroup {
    let digest: String
    let size: Int64
    let urls: [URL]
}

struct DuplicateFinderReport {
    let groups: [DuplicateFileGroup]
    let scannedFileCount: Int
    let incomplete: Bool

    var duplicateFileCount: Int { groups.reduce(0) { $0 + $1.urls.count } }
    var reclaimableBytes: Int64 { groups.reduce(0) { $0 + Int64(max(0, $1.urls.count - 1)) * $1.size } }

    var summary: String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        let message = String(
            format: L10n.text("Found %d duplicate groups containing %d files. Logical duplicate size: %@."),
            groups.count,
            duplicateFileCount,
            formatter.string(fromByteCount: reclaimableBytes)
        )
        return incomplete ? L10n.text("Incomplete scan") + " · " + message : message
    }

    var text: String {
        guard !groups.isEmpty else { return incomplete ? summary : L10n.text("No duplicate files were found.") }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        var lines: [String] = [summary, ""]
        for (index, group) in groups.enumerated() {
            lines.append("#\(index + 1) · \(formatter.string(fromByteCount: group.size)) · SHA-256 \(group.digest)")
            lines.append(contentsOf: group.urls.map(\.path))
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}

enum DuplicateFinderService {
    static func find(in root: URL, showHidden: Bool, limit: Int = 100_000) -> DuplicateFinderReport {
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !showHidden { options.insert(.skipsHiddenFiles) }
        var incomplete = false
        var identities = Set<FileEntryIdentity>()
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: options,
            errorHandler: { _, _ in incomplete = true; return !Task.isCancelled }
        ) else { return DuplicateFinderReport(groups: [], scannedFileCount: 0, incomplete: true) }

        var filesBySize: [Int64: [URL]] = [:]
        var scanned = 0
        for case let url as URL in enumerator {
            if Task.isCancelled || scanned >= limit { incomplete = true; break }
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { incomplete = true; continue }
            guard values.isRegularFile == true else { continue }
            scanned += 1
            guard let identity = FileEntryIdentity(at: url), let size = values.fileSize else {
                incomplete = true
                continue
            }
            guard identities.insert(identity).inserted else { continue }
            filesBySize[Int64(size), default: []].append(url)
        }

        var duplicateGroups: [DuplicateFileGroup] = []
        for (size, candidates) in filesBySize where candidates.count > 1 {
            if Task.isCancelled { break }
            var byDigest: [String: [URL]] = [:]
            for url in candidates {
                if Task.isCancelled { break }
                guard let result = try? ChecksumService.sha256(for: [url]).first else {
                    incomplete = true
                    continue
                }
                byDigest[result.digest, default: []].append(url)
            }
            for (digest, urls) in byDigest where urls.count > 1 {
                duplicateGroups.append(.init(digest: digest, size: size, urls: urls.sorted { $0.path < $1.path }))
            }
        }
        duplicateGroups.sort {
            let lhsWaste = Int64(max(0, $0.urls.count - 1)) * $0.size
            let rhsWaste = Int64(max(0, $1.urls.count - 1)) * $1.size
            return lhsWaste == rhsWaste ? $0.urls[0].path < $1.urls[0].path : lhsWaste > rhsWaste
        }
        return DuplicateFinderReport(groups: duplicateGroups, scannedFileCount: scanned, incomplete: incomplete || Task.isCancelled)
    }
}
