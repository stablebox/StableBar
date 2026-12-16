import Foundation
import os

/// Trusts StableBar's hooks in Codex as Codex's `/hooks` does, through `codex app-server`. Codex runs a hook from its
/// hooks.json only once it's trusted, and keys each hook by its place in the file, such as `permission_request:1:0`.
enum CodexHookTrust {
    /// Trusts the hooks in `installer`'s file that run its command, where Codex doesn't trust them yet.
    @MainActor static func trust(_ installer: AgentHookInstaller) async throws {
        let keys = Set(places(of: installer.command, in: try Data(contentsOf: installer.file)).map { "\(installer.file.path):\($0)" })
        guard let codex = executableFile(named: "codex", path: shellEnvironment.withLock { $0["PATH"] ?? "" }) else {
            throw CommandFailure(message: "StableBar couldn’t find the codex command")
        }
        let server = Process()
        let input = Pipe()
        let output = Pipe()
        server.executableURL = codex
        server.arguments = ["app-server"]
        server.environment = shellEnvironment.withLock { $0 }.merging(["CODEX_HOME": installer.file.deletingLastPathComponent().path]) { $1 }
        server.standardInput = input
        server.standardOutput = output
        server.standardError = FileHandle.nullDevice
        // A write after Codex quits fails instead of ending StableBar with SIGPIPE.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let pending = OSAllocatedUnfairLock(initialState: Data())
        let (lines, continuation) = AsyncStream.makeStream(of: Data.self)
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
        // Finishing the lines too ends the wait when Codex's own child keeps the pipe open after it quits.
        let timeout = Task {
            try await Task.sleep(for: .seconds(30))
            server.terminate()
            continuation.finish()
        }
        defer {
            timeout.cancel()
            server.terminate()
        }
        func send(_ message: [String: Any]) throws {
            try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: message) + Data("\n".utf8))
        }
        var replies = lines.makeAsyncIterator()
        try send(["id": 1, "method": "initialize", "params": ["clientInfo": ["name": "stablebar", "version": "1"]]])
        _ = try await reply(to: 1, from: &replies)
        try send(["method": "initialized"])
        try send(["id": 2, "method": "hooks/list", "params": ["cwds": [FileManager.default.homeDirectoryForCurrentUser.path]]])
        let listed = try JSONDecoder().decode(HooksList.self, from: try await reply(to: 2, from: &replies))
        let ours = listed.result.data.flatMap(\.hooks).filter { keys.contains($0.key) }
        // Codex lists no hooks when it can't load its configuration or its hooks are turned off.
        guard ours.count == keys.count else { throw CommandFailure(message: "Codex didn’t list StableBar’s hooks") }
        let untrusted = ours.filter { $0.trustStatus != "trusted" }
        guard !untrusted.isEmpty else { return }
        let state = Dictionary(uniqueKeysWithValues: untrusted.map { ($0.key, ["trusted_hash": $0.currentHash]) })
        try send(["id": 3, "method": "config/batchWrite",
                  "params": ["edits": [["keyPath": "hooks.state", "value": state, "mergeStrategy": "upsert"]], "reloadUserConfig": true]])
        _ = try await reply(to: 3, from: &replies)
    }

    /// The places of the hooks that run `command` in `data`, a hooks.json, as Codex keys them after the file's path:
    /// the event in snake case, the group's index in the event and the hook's in the group.
    static func places(of command: String, in data: Data) -> [String] {
        guard let hooks = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["hooks"] as? [String: [[String: Any]]] else {
            return []
        }
        return hooks.flatMap { event, groups in
            let name = event.enumerated().map { $0.offset > 0 && $0.element.isUppercase ? "_\($0.element)" : "\($0.element)" }.joined().lowercased()
            return groups.enumerated().flatMap { group, entry in
                ((entry["hooks"] as? [[String: Any]]) ?? []).enumerated()
                    .filter { $0.element["command"] as? String == command }
                    .map { "\(name):\(group):\($0.offset)" }
            }
        }
    }

    private static func reply(to id: Int, from lines: inout AsyncStream<Data>.Iterator) async throws -> Data {
        while let line = await lines.next() {
            guard let envelope = try? JSONDecoder().decode(Envelope.self, from: line), envelope.id == id else { continue }
            if let error = envelope.error { throw CommandFailure(message: error.message) }
            return line
        }
        throw CommandFailure(message: "Codex stopped before it answered")
    }

    private struct Envelope: Decodable {
        struct Failure: Decodable { let message: String }
        let id: Int?
        let error: Failure?
    }

    private struct HooksList: Decodable {
        struct Result: Decodable { let data: [Entry] }
        struct Entry: Decodable { let hooks: [Hook] }
        struct Hook: Decodable {
            let key: String
            let currentHash: String
            /// managed, untrusted, trusted or modified.
            let trustStatus: String
        }
        let result: Result
    }
}
