import Foundation

struct JSONLines {
    private var tail = Data()
    private static let limit = 16 * 1024 * 1024

    mutating func consume(_ batch: Data, receive: (sending RPCObject) throws -> Void) throws {
        try batch.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let base = bytes.baseAddress else { return }
            var start = 0
            while let match = memchr(base.advanced(by: start), 10, bytes.count - start) {
                let newline = base.distance(to: UnsafeRawPointer(match))
                let line = batch[(batch.startIndex + start)..<(batch.startIndex + newline)]
                start = newline + 1
                guard tail.count + line.count <= Self.limit else { throw ChatFailure.protocolError }
                if tail.isEmpty {
                    if !line.isEmpty { try receive(Self.packet(line)) }
                } else {
                    tail.append(line)
                    try receive(Self.packet(tail))
                    tail = Data()
                }
            }
            guard tail.count + bytes.count - start <= Self.limit else { throw ChatFailure.protocolError }
            if start < bytes.count { tail.append(batch[(batch.startIndex + start)...]) }
        }
    }

    private static func packet(_ data: Data) throws -> RPCObject {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? RPCObject else {
            throw ChatFailure.protocolError
        }
        return object
    }
}
