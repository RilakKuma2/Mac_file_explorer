import Foundation
import Testing
@testable import MacExplorer

@Suite("ServerConnectionManager")
struct ServerConnectionManagerTests {
    @Test("Bare server names default to SMB")
    func defaultsToSMB() throws {
        let address = try ServerConnectionManager.shared.normalizedAddress("nas.local/Media")
        #expect(address == "smb://nas.local/Media")
    }

    @Test("SMB share addresses are preserved")
    func preservesSMBAddress() throws {
        let address = try ServerConnectionManager.shared.normalizedAddress("smb://192.168.1.20/share")
        #expect(address == "smb://192.168.1.20/share")
    }

    @Test("Unsupported server protocols are rejected")
    func rejectsUnsupportedProtocol() {
        #expect(throws: ServerConnectionError.self) {
            try ServerConnectionManager.shared.normalizedAddress("ssh://server.local/home")
        }
    }

    @Test("Saved addresses drop passwords on migration, addition and replacement")
    func removeSecrets() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "MacExplorerRecentServers"
        defaults.set(["smb://name:p%40ss@nas.local/share"], forKey: key)
        let manager = ServerConnectionManager(defaults: defaults)
        #expect(manager.savedServers == ["smb://name@nas.local/share"])
        try manager.save("ftp://name:secret@host.local/path")
        #expect(manager.savedServers.first == "ftp://name@host.local/path")
        try manager.replace("ftp://name@host.local/path", with: "https://user:secret@host.local/new")
        #expect(defaults.stringArray(forKey: key) == ["https://user@host.local/new", "smb://name@nas.local/share"])
    }
}
