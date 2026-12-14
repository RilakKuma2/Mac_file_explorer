import Foundation

enum FileContentPreview {
    static func hasUTF16BOM(_ data: Data) -> Bool {
        data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff])
    }

    static func decode(_ data: Data, truncated: Bool) -> String {
        if hasUTF16BOM(data) {
            if let text = String(data: data, encoding: .utf16) { return text }
            if truncated, let text = String(data: data.dropLast(2), encoding: .utf16) { return text }
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        // Discard only an incomplete final scalar from a bounded read.
        if truncated {
            for count in 1...3 where count <= data.count {
                let tail = data.suffix(count)
                guard let lead = tail.first, !(0x80...0xbf).contains(lead) else { continue }
                let length: Int
                switch lead {
                case 0xc2...0xdf: length = 2
                case 0xe0...0xef: length = 3
                case 0xf0...0xf4: length = 4
                default: length = 0
                }
                if count < length, let text = String(data: data.dropLast(count), encoding: .utf8) { return text }
                break
            }
        }
        if let text = String(data: data, encoding: .isoLatin1) { return text }
        return L10n.text("This file cannot be decoded as text. Switch to Hex view.")
    }

    private static let digits = Array("0123456789ABCDEF".utf8)

    static func hexDump(_ data: Data) -> String {
        var buffer: [UInt8] = []
        buffer.reserveCapacity((data.count + 15) / 16 * 76)
        for offset in stride(from: 0, to: data.count, by: 16) {
            if Task.isCancelled { return "" }
            if offset != 0 { buffer.append(10) }
            for shift in stride(from: 28, through: 0, by: -4) {
                buffer.append(digits[(offset >> shift) & 15])
            }
            buffer.append(32)
            let start = data.startIndex + offset
            let row = data[start..<min(start + 16, data.endIndex)]
            for byte in row {
                buffer.append(32)
                buffer.append(digits[Int(byte >> 4)])
                buffer.append(digits[Int(byte & 15)])
            }
            buffer.append(contentsOf: repeatElement(32, count: (16 - row.count) * 3 + 2))
            for byte in row { buffer.append((32...126).contains(byte) ? byte : 46) }
        }
        return String(decoding: buffer, as: UTF8.self)
    }
}
