import Foundation
import Testing
@testable import MacExplorer

@Suite("Localization")
struct LocalizationTests {
    @Test("Direct and conditional text keys have translations with compatible format arguments")
    func translatedKeys() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sources = try FileManager.default.contentsOfDirectory(
            at: root.appendingPathComponent("Sources/MacExplorer"), includingPropertiesForKeys: nil
        )
        var keys: Set<String> = []
        for file in sources where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            // Limit this check to literal keys, including the two branches of a ternary.
            for call in source.matches(of: #/L10n\.text\((?:[^()"\n]+\?\s*)?"([^"\\]+)"(?:\s*:\s*"([^"\\]+)")?\)/#) {
                keys.insert(String(call.1))
                if let alternate = call.2 { keys.insert(String(alternate)) }
            }
        }
        #expect(!keys.isEmpty)
        for language in AppLanguage.allCases where language != .system && language != .english {
            let url = root.appendingPathComponent("Resources/\(language.rawValue).lproj/Localizable.strings")
            let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
            let strings = try #require(plist as? [String: String])
            let missing = keys.filter { strings[$0, default: ""].isEmpty }
            #expect(missing.isEmpty, "\(language.rawValue) missing \(missing.sorted())")
            for (key, value) in strings where key.contains("%") || value.contains("%") {
                #expect(arguments(key) == arguments(value), "\(language.rawValue) format mismatch for \(key)")
            }
        }
    }

    // Some languages put the total before the selection count using %2$d and %1$d.
    private func arguments(_ string: String) -> [String] {
        var next = 1
        return string.matches(of: #/%(?:(\d+)\$)?([@d%])/#).map { match in
            if match.2 == "%" { return "%%" }
            let position = match.1.flatMap { Int($0) } ?? next
            next += 1
            return "\(position)\(match.2)"
        }.sorted()
    }
}
