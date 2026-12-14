import Foundation
import Testing
@testable import MacExplorer

struct FinderSidebarProviderTests {
    @Test func preservesCustomFavoritesInOrder() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let child = directory.appendingPathComponent("Test", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = FinderSidebarProvider { [child, directory, child] }
        let paths = provider.favorites().map { $0.url.path }
        #expect(Array(paths.prefix(2)) == [child.path, directory.path])
        #expect(paths.filter { $0 == child.path }.count == 1)
    }

    @Test func usesStandardLocationsForMissingOrStaleFavorites() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let standard = FinderSidebarProvider { [] }.favorites()
        #expect(standard.contains { $0.url == FileManager.default.homeDirectoryForCurrentUser })
        #expect(FinderSidebarProvider { [missing] }.favorites() == standard)
    }
}
