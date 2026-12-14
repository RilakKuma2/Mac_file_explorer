import CoreServices
import Foundation

/// Keep access to user-configured Finder favorites separate from the standard sidebar.
/// The caller falls back to standard locations when this legacy list is unavailable.
enum LegacyFinderFavorites {
    @available(macOS, deprecated: 10.11, message: "Finder favorites rely on the legacy shared file list")
    static func read() -> [URL] {
        let identifier = kLSSharedFileListFavoriteItems.takeUnretainedValue()
        guard let list = LSSharedFileListCreate(nil, identifier, nil)?.takeRetainedValue(),
              let items = LSSharedFileListCopySnapshot(list, nil)?.takeRetainedValue() as? [LSSharedFileListItem] else {
            return []
        }
        // Refreshing the sidebar should never prompt for credentials or mount a volume.
        let flags = LSSharedFileListResolutionFlags(kLSSharedFileListNoUserInteraction | kLSSharedFileListDoNotMountVolumes)
        return items.compactMap { item in
            LSSharedFileListItemCopyResolvedURL(item, flags, nil)?.takeRetainedValue() as URL?
        }
    }
}
