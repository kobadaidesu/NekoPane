import Foundation

let count = 10_000
let repeats = 25
let capacity = 64 * 1024
let profiling = CommandLine.arguments.dropFirst().contains("--profile")

enum Variant: String, CaseIterable {
    case firstIndex, swift, rustScan, codable, rustDecode
}

final class Reader {
    let variant: Variant
    private var offsets = [UInt16](repeating: 0, count: capacity)
    private var output = [UInt8](repeating: 0, count: capacity)
    private var ends = [Int](repeating: 0, count: 5)
    private let decoder = JSONDecoder()

    init(_ variant: Variant) {
        self.variant = variant
    }

    func scan(_ data: Data, emit: (Int) -> Void) {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let base = bytes.baseAddress else { return }
            var pos = 0
            switch variant {
            case .firstIndex:
                while let i = bytes[pos...].firstIndex(of: 10) {
                    emit(i)
                    pos = i + 1
                }
            case .swift, .codable, .rustDecode:
                while let p = memchr(base.advanced(by: pos), 10, bytes.count - pos) {
                    let i = base.distance(to: UnsafeRawPointer(p))
                    emit(i)
                    pos = i + 1
                }
            case .rustScan:
                let n = find_lines(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &offsets, capacity)
                precondition((0...bytes.count).contains(n))
                for i in 0..<n { emit(Int(offsets[i])) }
            }
        }
    }
}

struct Fixture {
    let chunks: [Data]
    let answer: String
    let checksum: Int
    let bytes: Int

    init(chunkSize: Int) {
        let pieces = ["defer f()\n", "猫が考えています。🌸", "  \"ok\" \\t\n", "return err"]
        var wire = Data()
        var expected = ""
        var sum = 0
        for i in 0..<count {
            let piece = pieces[i % pieces.count]
            let delta = String(decoding: try! JSONEncoder().encode(piece), as: UTF8.self)
            let line = #"{"method":"item/agentMessage/delta","params":{"threadId":"t","turnId":"r","itemId":"msg","delta":\#(delta)}}"#
            wire.append(contentsOf: line.utf8)
            sum = sum &* 31 &+ wire.count
            wire.append(10)
            expected += piece
        }
        precondition(expected.count == 100_000)
        answer = expected
        checksum = sum
        bytes = wire.count
        chunks = stride(from: 0, to: wire.count, by: chunkSize).map {
            wire.subdata(in: $0..<min($0 + chunkSize, wire.count))
        }
    }
}

func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

struct Packet: Decodable {
    struct Params: Decodable {
        let threadId, turnId, itemId, delta: String
    }
    let method: String
    let params: Params
}

extension Reader {
    func read(_ data: Data) -> Packet {
        switch variant {
        case .codable:
            return try! decoder.decode(Packet.self, from: data)
        case .rustDecode:
            let ok = data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                read_delta(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count,
                           &output, capacity, &ends)
            }
            precondition(ok)
            func field(_ i: Int) -> String {
                String(decoding: output[(i == 0 ? 0 : ends[i - 1])..<ends[i]], as: UTF8.self)
            }
            return Packet(method: field(0), params: Packet.Params(
                threadId: field(1), turnId: field(2), itemId: field(3), delta: field(4)))
        default:
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let method = object["method"] as? String,
                  let p = object["params"] as? [String: Any],
                  let thread = p["threadId"] as? String, let turn = p["turnId"] as? String,
                  let item = p["itemId"] as? String, let delta = p["delta"] as? String
            else { fatalError("Invalid notification") }
            return Packet(method: method, params: Packet.Params(
                threadId: thread, turnId: turn, itemId: item, delta: delta))
        }
    }
}

struct Result {
    var frames = 0
    var checksum = 0
    var answer = ""
    var decodeTime: UInt64 = 0

    mutating func append(_ line: Data, reader: Reader, profile: Bool) {
        let start = profile ? now() : 0
        let packet = reader.read(line)
        let p = packet.params
        precondition(packet.method == "item/agentMessage/delta")
        precondition(p.threadId == "t" && p.turnId == "r" && p.itemId == "msg")
        if profile { decodeTime += now() - start }
        answer.append(p.delta)
    }
}

func run(
    _ fixture: Fixture, reader: Reader, decode: Bool, profile: Bool
) -> Result {
    var result = Result()
    var tail = Data()
    var consumed = 0
    for batch in fixture.chunks {
        var start = 0
        reader.scan(batch) { end in
            result.frames += 1
            result.checksum = result.checksum &* 31 &+ (consumed + end)
            if decode {
                let line = batch[(batch.startIndex + start)..<(batch.startIndex + end)]
                if tail.isEmpty {
                    result.append(line, reader: reader, profile: profile)
                } else {
                    tail.append(line)
                    result.append(tail, reader: reader, profile: profile)
                    tail = Data()
                }
            }
            start = end + 1
        }
        if decode && start < batch.count { tail.append(batch[(batch.startIndex + start)...]) }
        consumed += batch.count
    }
    precondition(tail.isEmpty)
    return result
}

func check() {
    for size in [0, 1, 33, capacity] {
        let batch = Data(repeating: 10, count: size)
        for reader in Variant.allCases.map(Reader.init) {
            var events = 0
            reader.scan(batch) { i in
                precondition(i == events)
                events += 1
            }
            precondition(events == size)
        }
    }
}

func report(_ name: String, _ values: [Double]) {
    let sorted = values.sorted()
    let ms = [0.5, 0.95, 0, 1].map { p in
        String(format: "%.4f", sorted[max(0, Int(ceil(Double(values.count) * p)) - 1)])
    }
    print(name, ms.joined(separator: " "))
}

func benchmark(_ fixture: Fixture, decode: Bool) {
    var results: [Variant: [Double]] = [:]
    let variants: [Variant] = decode ? Variant.allCases : [.firstIndex, .swift, .rustScan]
    let readers = variants.map(Reader.init)
    for trial in 0...(profiling ? 1 : repeats) {
        for i in variants.indices {
            let reader = readers[(i + trial) % readers.count]
            let variant = reader.variant
            let start = now()
            let output = run(fixture, reader: reader, decode: decode, profile: profiling)
            let elapsed = now() - start
            precondition(output.frames == count && output.checksum == fixture.checksum)
            if decode { precondition(output.answer.utf8.elementsEqual(fixture.answer.utf8)) }
            if trial == 0 { continue }
            results[variant, default: []].append(Double(elapsed) / 1e6)
            if profiling {
                print(variant.rawValue, "decode + validation %",
                      String(format: "%.1f", 100 * Double(output.decodeTime) / Double(elapsed)))
            }
        }
    }
    if profiling { return }
    for variant in variants {
        report((decode ? "decode " : "scan ") + variant.rawValue, results[variant]!)
    }
}

check()
if !profiling { print("Samples per case", repeats, "ms per stream, p50 p95 min max") }
for chunkSize in [173, capacity] {
    let fixture = Fixture(chunkSize: chunkSize)
    print(chunkSize, "byte chunks,", fixture.chunks.count, "batches,", fixture.bytes,
          "wire bytes,", count, "events,", fixture.answer.count, "answer characters")
    if !profiling { benchmark(fixture, decode: false) }
    benchmark(fixture, decode: true)
}
print("All checks passed")
