import Foundation
import Testing
@testable import MacExplorer

struct FileContentPreviewTests {
    @Test func truncatedUnicode() {
        let limit = 4 * 1024 * 1024
        let text = String(repeating: "한", count: limit / 3 + 1)
        let prefix = Data(text.utf8.prefix(limit))
        #expect(FileContentPreview.decode(prefix, truncated: true) == String(text.dropLast()))
        for count in 1...3 {
            let bytes = Data("한글".utf8) + Data("😀".utf8.prefix(count))
            #expect(FileContentPreview.decode(bytes, truncated: true) == "한글")
        }
        #expect(FileContentPreview.decode(Data("끝".utf8), truncated: true) == "끝")
    }

    @Test func encodings() throws {
        let unicode = try #require("한글".data(using: .utf16))
        #expect(FileContentPreview.hasUTF16BOM(unicode))
        #expect(FileContentPreview.decode(unicode, truncated: false) == "한글")
        let latin = Data([0x63, 0x61, 0x66, 0xe9])
        #expect(FileContentPreview.decode(latin, truncated: false) == "café")
    }

    @Test func dumpLayout() {
        #expect(FileContentPreview.hexDump(Data()).isEmpty)
        let bytes = Data([0] + Array(0x41...0x50) + [0xff])
        let result = FileContentPreview.hexDump(bytes.dropFirst())
        let lines = result.split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines.first == "00000000  41 42 43 44 45 46 47 48 49 4A 4B 4C 4D 4E 4F 50  ABCDEFGHIJKLMNOP")
        let expected = "00000010  FF" + String(repeating: " ", count: 47) + "."
        #expect(String(lines.last ?? "") == expected)
    }

    @Test func fullHexPreview() {
        let bytes = Data(repeating: 99, count: 512 * 1024)
        let start = ProcessInfo.processInfo.systemUptime
        let result = FileContentPreview.hexDump(bytes)
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        #expect(result.utf8.count == 2_490_367)
        if ProcessInfo.processInfo.environment["MAC_EXPLORER_COPY_BENCHMARK"] != nil {
            print("HEX_BENCH seconds=\(elapsed)")
        }
    }
}
