import Darwin
import Foundation

/// Bound generated names without truncating a user-supplied transfer name
/// before a conflict occurs. Reserve space for the number and extension first.
struct GeneratedFilename {
    let limit: Int

    init(in directory: URL) {
        let maximum = directory.withUnsafeFileSystemRepresentation { pathconf($0, _PC_NAME_MAX) }
        limit = maximum > 0 ? maximum : Int(NAME_MAX)
    }

    func make(stem: String, suffix: String, fileExtension: String) -> String {
        let tail = suffix + fileExtension
        if stem.utf8.count + tail.utf8.count <= limit { return stem + tail }
        let remaining = limit - tail.utf8.count
        if remaining > 0 {
            let base = prefix(stem, fitting: remaining)
            return (base.isEmpty ? "_" : base) + tail
        }
        // An extension alone can consume the entire limit. Keep the number
        // distinct even when that extension has to be shortened as well.
        return "_" + suffix + prefix(fileExtension, fitting: limit - suffix.utf8.count - 1)
    }

    private func prefix(_ value: String, fitting budget: Int) -> String {
        var remaining = budget
        var end = value.startIndex
        while end < value.endIndex {
            remaining -= value[end].utf8.count
            guard remaining >= 0 else { break }
            value.formIndex(after: &end)
        }
        return String(value[..<end])
    }
}
