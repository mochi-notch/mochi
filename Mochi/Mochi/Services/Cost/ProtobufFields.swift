import Foundation

/// The top-level fields of one protobuf message. Nil for malformed or implausibly large data.
nonisolated struct ProtobufFields: Sendable {
    /// More values than any real record holds, so damaged data can't use up memory.
    static let maxValueCount = 100_000

    private enum FieldValue: Sendable {
        case varint(UInt64)
        case bytes(Data)
        /// A fixed32 or fixed64 value. Kept only so a field that changed to one isn't taken as absent.
        case fixedWidth
    }

    private let fields: [Int: [FieldValue]]

    init?(_ data: Data) {
        var parsed: [Int: [FieldValue]] = [:]
        let valid = data.withUnsafeBytes { buffer -> Bool in
            var pos = 0
            var valueCount = 0
            while pos < buffer.count {
                valueCount += 1
                guard valueCount <= Self.maxValueCount else { return false }
                guard let tag = Self.readVarint(buffer, &pos) else { return false }
                let fieldNumber = tag >> 3
                let wireType = tag & 0x07
                guard fieldNumber != 0, fieldNumber <= UInt64(Int.max) else { return false }
                let field = Int(fieldNumber)

                switch wireType {
                case 0:
                    guard let value = Self.readVarint(buffer, &pos) else { return false }
                    parsed[field, default: []].append(.varint(value))
                case 1:
                    guard buffer.count - pos >= 8 else { return false }
                    pos += 8
                    parsed[field, default: []].append(.fixedWidth)
                case 2:
                    guard let length = Self.readVarint(buffer, &pos) else { return false }
                    let remaining = buffer.count - pos
                    guard length <= UInt64(remaining) else { return false }
                    let end = pos + Int(length)
                    // A slice shares the message's memory instead of copying it.
                    let start = data.startIndex
                    parsed[field, default: []].append(.bytes(data[(start + pos)..<(start + end)]))
                    pos = end
                case 5:
                    guard buffer.count - pos >= 4 else { return false }
                    pos += 4
                    parsed[field, default: []].append(.fixedWidth)
                default:
                    // Reject deprecated groups (3, 4) and invalid wire types (6, 7).
                    return false
                }
            }
            return true
        }
        guard valid else { return nil }
        self.fields = parsed
    }

    func varint(_ field: Int) -> UInt64? {
        guard let values = fields[field] else { return nil }
        for value in values.reversed() {
            if case .varint(let v) = value { return v }
        }
        return nil
    }

    /// A number that may be left out when zero. Nil when the field holds something other than a number.
    func count(_ field: Int) -> UInt64? {
        guard let values = fields[field] else { return 0 }
        guard case .varint(let value) = values.last else { return nil }
        return value
    }

    func bytes(_ field: Int) -> Data? {
        guard let values = fields[field] else { return nil }
        for value in values.reversed() {
            if case .bytes(let d) = value { return d }
        }
        return nil
    }

    func varints(_ field: Int) -> [UInt64] {
        guard let values = fields[field] else { return [] }
        var result: [UInt64] = []
        for value in values {
            switch value {
            case .varint(let v):
                guard result.count < Self.maxValueCount else { return [] }
                result.append(v)
            case .bytes(let data):
                let ok = data.withUnsafeBytes { buffer -> Bool in
                    var pos = 0
                    while pos < buffer.count {
                        guard result.count < Self.maxValueCount,
                              let v = Self.readVarint(buffer, &pos) else { return false }
                        result.append(v)
                    }
                    return true
                }
                if !ok { return [] }
            case .fixedWidth:
                return []
            }
        }
        return result
    }

    private static func readVarint(_ buffer: UnsafeRawBufferPointer, _ pos: inout Int) -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while pos < buffer.count {
            let byte = buffer[pos]
            pos += 1
            if shift == 63 && byte > 1 { return nil }
            result |= UInt64(byte & 0x7f) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
        }
        return nil
    }
}
