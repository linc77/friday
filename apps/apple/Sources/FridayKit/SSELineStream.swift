import Foundation

/// Splits an asynchronous byte stream on SSE line endings only (CR, LF, CRLF).
/// Unlike Foundation's `AsyncBytes.lines`, this does not split on Unicode line
/// separators such as U+2028, U+2029, or U+0085 inside JSON `data:` payloads.
struct SSELineSequence<Base: AsyncSequence>: AsyncSequence where Base.Element == UInt8 {
    typealias Element = String

    let base: Base

    struct AsyncIterator: AsyncIteratorProtocol {
        var iterator: Base.AsyncIterator
        var buffer: [UInt8] = []
        var skipNextLF = false
        var finished = false

        mutating func next() async throws -> String? {
            if finished { return nil }
            while let byte = try await iterator.next() {
                if skipNextLF {
                    skipNextLF = false
                    if byte == 0x0A { continue }
                }
                if byte == 0x0A || byte == 0x0D {
                    if byte == 0x0D { skipNextLF = true }
                    if buffer.isEmpty { continue }
                    let line = String(decoding: buffer, as: UTF8.self)
                    buffer.removeAll(keepingCapacity: true)
                    return line
                }
                buffer.append(byte)
            }
            finished = true
            guard !buffer.isEmpty else { return nil }
            let line = String(decoding: buffer, as: UTF8.self)
            buffer.removeAll(keepingCapacity: false)
            return line
        }
    }

    func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(iterator: base.makeAsyncIterator())
    }
}

extension AsyncSequence where Element == UInt8 {
    var sseLines: SSELineSequence<Self> {
        SSELineSequence(base: self)
    }
}
