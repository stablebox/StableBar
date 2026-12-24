import Foundation

/// Trusts StableBar's hooks in Codex as Codex's `/hooks` does, through `codex app-server`. Codex runs a hook from its
/// hooks.json only once it's trusted, and keys each hook by its place in the file, such as `permission_request:1:0`.
enum CodexHookTrust {
    /// Trusts the hooks in `installer`'s file that run its command, where Codex doesn't trust them yet.
    @MainActor static func trust(_ installer: AgentHookInstaller) async throws {
        let keys = Set(places(of: installer.command, in: try Data(contentsOf: installer.file)).map { "\(installer.file.path):\($0)" })
        guard let codex = executableFile(named: "codex", path: shellEnvironment.withLock { $0["PATH"] ?? "" }) else {
            throw CommandFailure(message: "StableBar couldn’t find the codex command")
        }
        try await CodexServer.run(codex, environment: ["CODEX_HOME": installer.file.deletingLastPathComponent().path]) {
            try await trust(keys, on: $0)
        }
    }

    private static func trust(_ keys: Set<String>, on server: CodexServer) async throws {
        func json(_ value: some Encodable) throws -> String { String(decoding: try JSONEncoder().encode(value), as: UTF8.self) }
        let hooks = try await server.call("hooks/list", json(["cwds": [FileManager.default.homeDirectoryForCurrentUser.path]]))
        let listed = try JSONDecoder().decode(HooksList.self, from: hooks)
        let ours = listed.result.data.flatMap(\.hooks).filter { keys.contains($0.key) }
        // Codex lists no hooks when it can't load its configuration or its hooks are turned off.
        guard ours.count == keys.count else { throw CommandFailure(message: "Codex didn’t list StableBar’s hooks") }
        let untrusted = ours.filter { $0.trustStatus != "trusted" }
        guard !untrusted.isEmpty else { return }
        let state = Dictionary(uniqueKeysWithValues: untrusted.map { ($0.key, ["trusted_hash": $0.currentHash]) })
        _ = try await server.call("config/batchWrite", """
            {"edits":[{"keyPath":"hooks.state","value":\(json(state)),"mergeStrategy":"upsert"}],"reloadUserConfig":true}
            """)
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
