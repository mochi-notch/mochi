import Foundation

/// Finds the exact bytes of a top-level member of a JSON object that has already been decoded once.
nonisolated enum RawJSONMember {
    /// Nil when the key is missing, or appears more than once so that readers could disagree on which one counts.
    static func value(forKey key: String, in json: Data) -> Data? {
        let bytes = [UInt8](json)
        var index = 0
        var found: Range<Int>?

        skipWhitespace(in: bytes, from: &index)
        guard bytes[safe: index] == UInt8(ascii: "{") else { return nil }
        index += 1
        while true {
            skipWhitespace(in: bytes, from: &index)
            let keyStart = index
            guard bytes[safe: index] == UInt8(ascii: "\""), skipString(in: bytes, from: &index),
                  let name = try? JSONDecoder().decode(String.self, from: Data(bytes[keyStart..<index])) else { return nil }
            skipWhitespace(in: bytes, from: &index)
            guard bytes[safe: index] == UInt8(ascii: ":") else { return nil }
            index += 1
            skipWhitespace(in: bytes, from: &index)

            let valueStart = index
            guard skipValue(in: bytes, from: &index) else { return nil }
            if name == key {
                guard found == nil else { return nil }
                found = valueStart..<index
            }

            skipWhitespace(in: bytes, from: &index)
            guard bytes[safe: index] == UInt8(ascii: ",") else { break }
            index += 1
        }
        guard bytes[safe: index] == UInt8(ascii: "}") else { return nil }
        return found.map { Data(bytes[$0]) }
    }

    /// Stops at the comma, bracket or space after the value.
    private static func skipValue(in bytes: [UInt8], from index: inout Int) -> Bool {
        var depth = 0
        while let byte = bytes[safe: index] {
            switch byte {
            case UInt8(ascii: "\""):
                guard skipString(in: bytes, from: &index) else { return false }
                if depth == 0 { return true }
                continue
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                if depth == 0 { return true }
                depth -= 1
                if depth == 0 {
                    index += 1
                    return true
                }
            case UInt8(ascii: ","), 0x20, 0x09, 0x0A, 0x0D:
                if depth == 0 { return true }
            default:
                break
            }
            index += 1
        }
        return false
    }

    private static func skipString(in bytes: [UInt8], from index: inout Int) -> Bool {
        index += 1
        while let byte = bytes[safe: index] {
            index += byte == UInt8(ascii: "\\") ? 2 : 1
            if byte == UInt8(ascii: "\"") { return true }
        }
        return false
    }

    private static func skipWhitespace(in bytes: [UInt8], from index: inout Int) {
        while let byte = bytes[safe: index], [0x20, 0x09, 0x0A, 0x0D].contains(byte) { index += 1 }
    }
}

private nonisolated extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
