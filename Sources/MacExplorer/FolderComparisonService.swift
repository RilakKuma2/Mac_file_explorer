import Foundation

struct FolderComparisonReport {
    let leftOnly: [String]
    let rightOnly: [String]
    let different: [String]
    let identicalCount: Int
    let unreadableCount: Int

    var summary: String {
        let counts = String(
            format: L10n.text("%d only on left, %d only on right, %d different, %d identical."),
            leftOnly.count, rightOnly.count, different.count, identicalCount
        )
        return unreadableCount == 0 ? counts : L10n.text("Incomplete comparison") + " · " + counts
    }

    var text: String { formatted(limit: 2_000) }

    func formatted(limit: Int) -> String {
        var lines: [String] = [summary, ""]
        append(title: L10n.text("Only on left"), values: leftOnly, marker: "←", limit: limit, to: &lines)
        append(title: L10n.text("Only on right"), values: rightOnly, marker: "→", limit: limit, to: &lines)
        append(title: L10n.text("Different"), values: different, marker: "≠", limit: limit, to: &lines)
        if unreadableCount > 0 {
            lines.append(String(format: L10n.text("Could not compare %d items."), unreadableCount))
        } else if leftOnly.isEmpty && rightOnly.isEmpty && different.isEmpty {
            lines.append(L10n.text("The folder contents match."))
        }
        return lines.joined(separator: "\n")
    }

    private func append(title: String, values: [String], marker: String, limit: Int, to lines: inout [String]) {
        guard !values.isEmpty else { return }
        lines.append("\(title) (\(values.count))")
        for value in values.prefix(limit) { lines.append("\(marker)  \(value)") }
        if values.count > limit {
            lines.append(String(format: L10n.text("…and %d more"), values.count - limit))
        }
        lines.append("")
    }
}

enum FolderComparisonService {
    private enum Entry {
        case directory
        case link(String)
        case regular(URL, Int)

        func differs(from other: Entry) throws -> Bool {
            switch (self, other) {
            case (.directory, .directory): return false
            case let (.link(a), .link(b)): return a != b
            case let (.regular(a, leftSize), .regular(b, rightSize)):
                guard leftSize == rightSize else { return true }
                let left = try FileHandle(forReadingFrom: a)
                defer { try? left.close() }
                let right = try FileHandle(forReadingFrom: b)
                defer { try? right.close() }
                while true {
                    try Task.checkCancellation()
                    let x = try left.read(upToCount: 1_048_576) ?? Data()
                    let y = try right.read(upToCount: 1_048_576) ?? Data()
                    if x != y { return true }
                    if x.isEmpty { return false }
                }
            default: return true
            }
        }
    }

    static func compare(left: URL, right: URL) -> FolderComparisonReport {
        var errors = 0
        let a = entries(in: left, errors: &errors)
        let b = entries(in: right, errors: &errors)
        let leftPaths = Set(a.keys)
        let rightPaths = Set(b.keys)
        var different: [String] = []
        var matched = 0
        for path in leftPaths.intersection(rightPaths) {
            if Task.isCancelled { errors += 1; break }
            guard let lhs = a[path], let rhs = b[path] else { continue }
            do {
                if try lhs.differs(from: rhs) { different.append(path) }
                else { matched += 1 }
            } catch { errors += 1 }
        }
        func ordered(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }
        return FolderComparisonReport(
            leftOnly: leftPaths.subtracting(rightPaths).sorted(by: ordered),
            rightOnly: rightPaths.subtracting(leftPaths).sorted(by: ordered),
            different: different.sorted(by: ordered),
            identicalCount: matched,
            unreadableCount: errors
        )
    }

    private static func entries(in root: URL, errors: inout Int) -> [String: Entry] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        var failures = 0
        defer { errors += failures }
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: Array(keys), options: [],
            errorHandler: { _, _ in failures += 1; return !Task.isCancelled }
        ) else { failures += 1; return [:] }
        var result: [String: Entry] = [:]
        for case let url as URL in enumerator {
            if Task.isCancelled { failures += 1; break }
            let relative = url.pathComponents.suffix(max(1, enumerator.level)).joined(separator: "/")
            do {
                let values = try url.resourceValues(forKeys: keys)
                if values.isSymbolicLink == true {
                    result[relative] = .link(try FileManager.default.destinationOfSymbolicLink(atPath: url.path))
                } else if values.isDirectory == true {
                    result[relative] = .directory
                } else if values.isRegularFile == true, let size = values.fileSize {
                    result[relative] = .regular(url, size)
                } else { failures += 1 }
            } catch { failures += 1 }
        }
        return result
    }
}
