import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

final class StdioTransport: Sendable {
    private let process = Process()
    private let input: FileHandle
    private let output: FileHandle
    private let writer = DispatchQueue(label: "NekoPane.stdin")

    convenience init(executable: URL, profile: CodexProfile) throws {
        try profile.prepare()
        try self.init(executable: executable, workspace: profile.workspace,
                      environment: profile.environment(for: executable), arguments: profile.arguments)
    }

    init(executable: URL, workspace: URL, environment: [String: String], arguments: [String]) throws {
        let pipe = Pipe()
        let (client, child) = try Self.inputPair()
        defer { try? child.close() }
        input = client
        output = pipe.fileHandleForReading
        process.executableURL = executable
        process.currentDirectoryURL = workspace
        process.environment = environment
        process.arguments = arguments
        process.standardInput = child
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw ChatFailure.unavailable
        }
    }

    func readBatch() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [output] in
                var bytes = Data(count: 64 * 1024)
                let count = bytes.withUnsafeMutableBytes { buffer in
                    var result: Int
                    repeat {
                        result = read(output.fileDescriptor, buffer.baseAddress, buffer.count)
                    } while result < 0 && errno == EINTR
                    return result
                }
                guard count > 0 else {
                    continuation.resume(throwing: ChatFailure.processExited)
                    return
                }
                bytes.count = count
                continuation.resume(returning: bytes)
            }
        }
    }

    func write(_ bytes: Data, failed: @escaping @Sendable () -> Void) {
        writer.async { [input] in
            bytes.withUnsafeBytes { buffer in
                var start = 0
                while start < buffer.count {
                    #if os(Linux)
                    let flags = Int32(MSG_NOSIGNAL)
                    #else
                    let flags: Int32 = 0
                    #endif
                    let n = send(input.fileDescriptor, buffer.baseAddress?.advanced(by: start), buffer.count - start, flags)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else {
                        failed()
                        return
                    }
                    start += n
                }
            }
        }
    }

    func finishInput() {
        writer.async { [input] in try? input.close() }
    }

    func close() {
        finishInput()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [process] in
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [process] in
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    func waitForExit() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { [process] in
                process.waitUntilExit()
                continuation.resume()
            }
        }
    }

    // A socket pair lets us suppress SIGPIPE only for this child's stdin.
    private static func inputPair() throws -> (FileHandle, FileHandle) {
        var descriptors: [Int32] = [-1, -1]
        #if os(Linux)
        let stream = Int32(SOCK_STREAM.rawValue)
        #else
        let stream = SOCK_STREAM
        #endif
        guard socketpair(AF_UNIX, stream, 0, &descriptors) == 0 else { throw ChatFailure.unavailable }
        let input = FileHandle(fileDescriptor: descriptors[0], closeOnDealloc: true)
        let child = FileHandle(fileDescriptor: descriptors[1], closeOnDealloc: true)
        for fd in descriptors {
            guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else { throw ChatFailure.unavailable }
        }
        #if !os(Linux)
        var enabled: Int32 = 1
        guard setsockopt(descriptors[0], SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            throw ChatFailure.unavailable
        }
        #endif
        return (input, child)
    }
}
