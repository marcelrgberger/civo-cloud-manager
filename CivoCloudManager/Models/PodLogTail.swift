import Foundation

/// Keeps one extra byte to distinguish an exact fit and a cut on a line boundary.
struct PodLogTail {
    private let capacity: Int
    private var bytes: [UInt8] = []
    private var start = 0

    init(byteLimit: Int = PodLogOptions.byteLimit) {
        capacity = byteLimit + 1
        bytes.reserveCapacity(capacity)
    }

    mutating func append(_ byte: UInt8) {
        if bytes.count < capacity {
            bytes.append(byte)
        } else {
            bytes[start] = byte
            start += 1
            if start == capacity { start = 0 }
        }
    }

    var data: Data {
        var result = Data(bytes[start...])
        result.append(contentsOf: bytes[..<start])
        return result
    }
}

struct PodLogSnapshot {
    let text: String
    let truncated: Bool

    init(data: Data, byteLimit: Int = PodLogOptions.byteLimit) {
        truncated = data.count > byteLimit
        var tail = data.suffix(byteLimit)
        if truncated, data[data.index(before: tail.startIndex)] != 0x0A {
            if let newline = tail.firstIndex(of: 0x0A), newline != tail.index(before: tail.endIndex) {
                tail = tail.suffix(from: tail.index(after: newline))
            } else {
                // A single oversized line can start in the middle of a UTF-8 scalar.
                tail = tail.drop(while: { $0 & 0xC0 == 0x80 })
            }
        }
        text = String(decoding: tail, as: UTF8.self)
    }
}
