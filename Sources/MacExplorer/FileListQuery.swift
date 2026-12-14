import Foundation

struct FileListQuery {
    let filterText: String
    let kindFilter: FileFilterKind
    let sort: FileSortDescriptor

    func evaluate(_ items: [FileItem], presorted: FileSortDescriptor? = nil) -> [FileItem] {
        if filterText.isEmpty && kindFilter == .all {
            return presorted == sort ? items : sort.sort(items)
        }
        let filtered = items.filter { item in
            if Task.isCancelled { return false }
            let matchesText = filterText.isEmpty
                || item.name.localizedCaseInsensitiveContains(filterText)
                || item.kind.localizedCaseInsensitiveContains(filterText)
            let matchesKind: Bool
            switch kindFilter {
            case .all:
                matchesKind = true
            case .folders:
                matchesKind = item.isDirectory
            case .images:
                matchesKind = item.isImage
            case .documents:
                matchesKind = ["txt", "rtf", "pdf", "doc", "docx", "pages", "md", "csv", "xls", "xlsx"].contains(item.url.pathExtension.lowercased())
            }
            return matchesText && matchesKind
        }
        return presorted == sort ? filtered : sort.sort(filtered)
    }
}
