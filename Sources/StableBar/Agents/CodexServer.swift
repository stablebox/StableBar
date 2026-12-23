import Foundation
import os

/// A running `codex app-server`, which answers requests and reports events with one line of JSON each.
actor CodexServer {
    private let server = Process()
    private let input = Pipe()
    private let continuation: AsyncStream<Data>.Continuation
    private let lines: AsyncStream<Data>
    private var timeout: Task<Void, Error>?
    private var requests = 0

    /// Runs `work` with a server of its own, which stops with it, or after `timeout`.
    static func run<Result: Sendable>(_ codex: URL, arguments: [String] = [], environment: [String: String] = [:],
                                      timeout: Duration = .seconds(30),
                                      _ work: @Sendable (CodexServer) async throws -> Result) async throws -> Result {
        let server = try CodexServer(codex, arguments: arguments, environment: environment)
        return try await withTaskCancellationHandler {
            do {
                try await server.greet(timeout: timeout)
                let result = try await work(server)
                await server.stop()
                return result
            } catch {
                await server.stop()
                throw error
            }
        } onCancel: {
            // A write that waits for Codex to read ends only with it.
            Task { await server.stop() }
        }
    }

    private init(_ codex: URL, arguments: [String], environment: [String: String]) throws {
        let output = Pipe()
        server.executableURL = codex
        server.arguments = ["app-server"] + arguments
        server.environment = shellEnvironment.withLock { $0 }.merging(environment) { $1 }
        server.currentDirectoryURL = FileManager.default.temporaryDirectory
        server.standardInput = input
        server.standardOutput = output
        server.standardError = FileHandle.nullDevice
        // A write after Codex quits fails instead of ending StableBar with SIGPIPE.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let pending = OSAllocatedUnfairLock(initialState: Data())
        let (lines, continuation) = AsyncStream.makeStream(of: Data.self)
        self.lines = lines
        self.continuation = continuation
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { continuation.finish(); return }
            let parsed = pending.withLock { pending -> [Data] in
                pending.append(data)
                var parsed: [Data] = []
                while let newline = pending.firstIndex(of: 10) {
                    parsed.append(Data(pending[..<newline]))
                    pending.removeSubrange(...newline)
                }
                return parsed
            }
            for line in parsed { continuation.yield(line) }
        }
        continuation.onTermination = { _ in output.fileHandleForReading.readabilityHandler = nil }
        try server.run()
    }

    private func greet(timeout: Duration) async throws {
        self.timeout = Task { [weak self] in
            try await Task.sleep(for: timeout)
            await self?.stop()
        }
        _ = try await call("initialize", #"{"clientInfo":{"name":"stablebar","version":"1"}}"#)
        try await send(#"{"method":"initialized"}"#)
    }

    /// Codex's reply to `method` with `params`, a JSON object.
    func call(_ method: String, _ params: String = "{}") async throws -> Data {
        requests += 1
        let id = requests
        try await send(#"{"id":\#(id),"method":"\#(method)","params":\#(params)}"#)
        while let line = await next() {
            guard let envelope = try? JSONDecoder().decode(Envelope.self, from: line), envelope.id == id else { continue }
            if let error = envelope.error { throw CommandFailure(message: error.message) }
            return line
        }
        throw CommandFailure(message: "Codex stopped before it answered")
    }

    /// The next line Codex prints, or nil once it stopped.
    func next() async -> Data? {
        var next = lines.makeAsyncIterator()
        return await next.next()
    }

    private func stop() {
        timeout?.cancel()
        server.terminate()
        // Codex's own child can keep the pipe open after it quits.
        continuation.finish()
    }

    /// Off the actor, since writing blocks while Codex doesn't read, and `stop` has to get through then.
    private func send(_ line: String) async throws {
        let input = input.fileHandleForWriting
        try await BlockingWork.run { try input.write(contentsOf: Data("\(line)\n".utf8)) }
    }

    private struct Envelope: Decodable {
        struct Failure: Decodable { let message: String }
        let id: Int?
        let error: Failure?
    }
}
