import Foundation

/// `StableBar hook AGENT`, the command a coding agent's hooks run: it reads the agent's event, tells the bar, and for a
/// permission request waits for the answer the user gives there and prints it for the agent. With no bar to tell, or no
/// answer, it prints nothing and the agent asks as it always does. `StableBar agent` does the same for any other program.
enum AgentHook {
    /// How often a waiting hook asks the bar for the user's answer.
    static let pollInterval = 0.25
    /// Brief wait before showing a non-question request from a T3 Code bypass-permissions session so an automatic
    /// decision by T3 Code (such as Claude Code's removal safety check) settles in the transcript first.
    static let bypassSettleInterval = 0.15

    @MainActor static func run(_ agent: AgentKind, url: URL) {
        // Antigravity parses hook stdout strictly as protojson.
        defer { if agent == .antigravity { print("{}") } }
        let started = Date.now
        let input = FileHandle.standardInput.readDataToEndOfFile()
        guard let payload = try? JSONDecoder().decode(ConfigurationValue.self, from: input) else { return }
        // Cursor sends a prompt only once its beforeSubmitPrompt hook lets it go on.
        if agent == .cursor, case let .object(fields) = payload, fields["hook_event_name"] == .string("beforeSubmitPrompt") {
            print(#"{"continue":true}"#)
        }
        guard let event = agent.event(from: payload, directory: FileManager.default.currentDirectoryPath) else { return }
        // Codex runs jobs of its own, such as writing its memories, in its own folder.
        let codexHome = ProcessInfo.processInfo.environment["CODEX_HOME"]
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex").path
        if agent == .codex, event.cwd.hasPrefix(codexHome + "/") { return }
        let t3Thread = ProcessInfo.processInfo.environment["T3CODE_THREAD_ID"]
        var delegated = false
        var delegatedThread: String?
        var transcriptWatcher: ClaudeTranscriptWatcher?
        if case let .object(fields) = payload {
            if agent == .codex, case let .string(transcript)? = fields["transcript_path"] {
                // With its reviewer on, as in T3 Code's threads, Codex answers its requests itself and nobody asks the user.
                if case .permissionRequest = event.kind, reviewsItsOwnRequests(transcript) { return }
                delegated = startedAsSubagent(transcript)
            }
            if agent == .claude, case let .permissionRequest(call, _) = event.kind {
                let mode: String? = if case let .string(value)? = fields["permission_mode"] { value } else { nil }
                // In dontAsk mode, Claude Code denies anything that would prompt without asking the user.
                if mode == "dontAsk" { return }
                let transcript = ClaudeTranscriptWatcher.transcriptPath(from: fields)
                let promptID: String? = if case let .string(value)? = fields["prompt_id"] { value } else { nil }
                if t3Thread != nil, mode == "bypassPermissions", call.name != "AskUserQuestion" {
                    Thread.sleep(forTimeInterval: bypassSettleInterval)
                }
                if let transcript {
                    let initial = ClaudeTranscriptWatcher.inspect(transcript, call: call, promptID: promptID, started: started)
                    if case .resolved = initial { return }
                    transcriptWatcher = ClaudeTranscriptWatcher(path: transcript, call: call, promptID: promptID, started: started, initial: initial)
                }
            }
            if case let .string(tool)? = fields["tool_name"], tool.hasSuffix("delegate_task"), let response = fields["tool_response"] {
                delegatedThread = childThread(in: response)
            }
        }
        guard let decision = send(event, agent: agent.name, t3Thread: t3Thread, delegated: delegated, delegatedThread: delegatedThread,
                                  url: url, resolvedElsewhere: { transcriptWatcher?.isResolved() ?? false }) else { return }
        switch decision {
        case .allow: print(output(["behavior": .string("allow")]))
        case .allowAlways:
            if case let .permissionRequest(_, alwaysAllow) = event.kind {
                print(output(["behavior": .string("allow"), "updatedPermissions": .array(alwaysAllow)]))
            }
        case let .answer(answers):
            if case let .permissionRequest(call, _) = event.kind, case let .object(input) = call.input {
                let updated = input.merging(["answers": .object(answers.mapValues { .string($0) })]) { $1 }
                print(output(["behavior": .string("allow"), "updatedInput": .object(updated)]))
            }
        case let .deny(message): print(output(["behavior": .string("deny"), "message": .string(message)]))
        case .release: break
        }
    }

    /// `StableBar agent NAME STATUS [TEXT]`: a session of a program without hooks, named `name` in the folder it runs in.
    /// For `ask` it returns 0 once the user approves, 1 once the user denies, after printing what to do instead, and 2
    /// without an answer.
    @MainActor static func report(name: String, kind: AgentHookEvent.Kind, url: URL) -> Int32 {
        let cwd = FileManager.default.currentDirectoryPath
        // A script reporting through `StableBar agent` isn't managed by T3 Code even when run inside a T3 Code thread.
        switch send(AgentHookEvent(session: "\(name):\(cwd)", cwd: cwd, kind: kind), agent: name,
                    t3Thread: nil, delegated: false, delegatedThread: nil, url: url) {
        case .allow, .allowAlways, .answer: return 0
        case let .deny(message):
            print(message)
            return 1
        case .release, nil:
            if case .permissionRequest = kind { return 2 }
            return 0
        }
    }

    /// What `StableBar agent` reports for `status`.
    static func kind(status: String, text: String?) throws -> AgentHookEvent.Kind {
        switch (status, text) {
        case ("working", _): return .prompt(text ?? "")
        case ("waiting", _): return .needsInput
        case ("done", _): return .stop(reply: text)
        case ("failed", _): return .failure(text ?? "Failed.")
        case ("ended", _): return .sessionEnd
        case let ("ask", text?):
            return .permissionRequest(AgentToolCall(name: "Command", input: .object(["command": .string(text)])), alwaysAllow: [])
        default: throw CommandFailure(message: "agent takes a name, then working, waiting, done, failed, ended, or ask with what to approve.")
        }
    }

    /// Whether Codex started the session in `transcript` for another thread, as the first line of its session file says:
    /// one T3 Code delegated, a subagent of Codex's own, or the reviewer that answers another thread's requests.
    static func startedAsSubagent(_ transcript: String) -> Bool {
        guard let file = FileHandle(forReadingAtPath: transcript) else { return false }
        defer { try? file.close() }
        var line = Data()
        while let chunk = try? file.read(upToCount: 65_536), !chunk.isEmpty {
            if let newline = chunk.firstIndex(of: 10) {
                line += chunk[..<newline]
                break
            }
            line += chunk
        }
        let meta = try? JSONDecoder().decode(CodexSessionMeta.self, from: line)
        return meta?.payload.thread_source == "subagent" || meta?.payload.parent_thread_id != nil
    }

    /// Whether Codex's reviewer answers the requests of the session in `transcript`, as the settings of its latest turn
    /// say. The file is mapped, so finding them from its end reads only the latest turn.
    static func reviewsItsOwnRequests(_ transcript: String) -> Bool {
        guard let data = try? Data(contentsOf: URL(filePath: transcript), options: .alwaysMapped),
              let marker = data.range(of: Data(#""type":"turn_context""#.utf8), options: .backwards) else { return false }
        let start = data[..<marker.lowerBound].lastIndex(of: 10).map { $0 + 1 } ?? data.startIndex
        let end = data[marker.upperBound...].firstIndex(of: 10) ?? data.endIndex
        return (try? JSONDecoder().decode(CodexTurnContext.self, from: data[start..<end]))?.payload.approvals_reviewer == "auto_review"
    }

    /// The `childThreadId` in a tool's answer, wherever the agent puts it: in the answer itself, in its content, or in a
    /// text of JSON there, as an MCP tool answers.
    static func childThread(in response: ConfigurationValue) -> String? {
        switch response {
        case let .object(fields):
            if case let .string(thread)? = fields["childThreadId"] { return thread }
            return fields.values.lazy.compactMap(childThread).first
        case let .array(items):
            return items.lazy.compactMap(childThread).first
        case let .string(text):
            return (try? JSONDecoder().decode(ConfigurationValue.self, from: Data(text.utf8))).flatMap(childThread)
        default:
            return nil
        }
    }

    private struct CodexSessionMeta: Decodable {
        struct Payload: Decodable {
            let thread_source: String?
            let parent_thread_id: String?
        }
        let payload: Payload
    }

    private struct CodexTurnContext: Decodable {
        struct Payload: Decodable { let approvals_reviewer: String? }
        let payload: Payload
    }

    /// Tells the bar about `event`, and for a permission request, waits for the user's answer there.
    @MainActor private static func send(_ event: AgentHookEvent, agent: String, t3Thread: String?, delegated: Bool,
                                        delegatedThread: String?, url: URL,
                                        resolvedElsewhere: () -> Bool = { false }) -> AgentDecision? {
        let (project, branch) = repository(at: event.cwd)
        let env = ProcessInfo.processInfo.environment
        let request = AgentHookRequest(agent: agent, event: event, hook: getpid(), parent: getppid(), project: project, branch: branch,
                                       t3Thread: t3Thread, delegated: delegated, delegatedThread: delegatedThread,
                                       rexBlock: env["REX_BLOCK"], rexBinDir: env["REX_BIN_DIR"])
        guard case let .object(reply)? = try? RuntimeControl.send(RuntimeRequest(action: .agent, agentEvent: request), url: url),
              case let .string(approval)? = reply["approval"] else { return nil }
        while true {
            Thread.sleep(forTimeInterval: pollInterval)
            if resolvedElsewhere() { return nil }
            guard case let .object(answer)? = try? RuntimeControl.send(RuntimeRequest(action: .agentAnswer, id: approval), url: url),
                  case let .string(decision)? = answer["decision"] else { return nil }
            switch decision {
            case "pending": continue
            case "allow": return .allow
            case "always": return .allowAlways
            case "answer":
                guard case let .object(answers)? = answer["answers"] else { return nil }
                return .answer(answers.compactMapValues { if case let .string(text) = $0 { text } else { nil } })
            case "deny":
                guard case let .string(message)? = answer["message"] else { return nil }
                return .deny(message)
            default: return .release
            }
        }
    }

    /// A permission request's answer, which Claude Code, Codex and StableBar's OpenCode plugin read alike.
    static func output(_ decision: [String: ConfigurationValue]) -> String {
        let output = ConfigurationValue.object(["hookSpecificOutput": .object([
            "hookEventName": .string("PermissionRequest"), "decision": .object(decision),
        ])])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try! encoder.encode(output), as: UTF8.self)
    }

    /// The folder holding the repository `path` is in, and its branch, or `path`'s own folder outside a repository. A
    /// worktree's `.git` is a file naming its git folder.
    static func repository(at path: String) -> (project: String, branch: String?) {
        var folder = URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL
        while folder.path != "/" {
            let git = folder.appending(path: ".git")
            if let link = try? String(contentsOf: git, encoding: .utf8), link.hasPrefix("gitdir: ") {
                let target = link.dropFirst("gitdir: ".count).trimmingCharacters(in: .whitespacesAndNewlines)
                let gitFolder = target.hasPrefix("/") ? URL(filePath: target) : folder.appending(path: target)
                return (folder.lastPathComponent, branch(head: gitFolder.appending(path: "HEAD")))
            }
            if FileManager.default.fileExists(atPath: git.appending(path: "HEAD").path) {
                return (folder.lastPathComponent, branch(head: git.appending(path: "HEAD")))
            }
            folder = folder.deletingLastPathComponent()
        }
        return (URL(filePath: path).lastPathComponent, nil)
    }

    /// The branch `HEAD` names, or its commit's first seven digits when it's detached.
    private static func branch(head: URL) -> String? {
        guard let text = try? String(contentsOf: head, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if text.hasPrefix("ref: refs/heads/") { return String(text.dropFirst("ref: refs/heads/".count)) }
        return text.isEmpty ? nil : String(text.prefix(7))
    }
}

/// Follows a Claude Code session's JSONL transcript to tell whether a tool call that triggered `PermissionRequest`
/// has already been resolved elsewhere — such as auto-denied by T3 Code or answered/denied in T3 Code or the terminal —
/// since Claude Code doesn't terminate waiting `PermissionRequest` hooks or emit `PostToolUse` on denial.
struct ClaudeTranscriptWatcher {
    enum InitialState: Equatable {
        /// The matching `tool_use` already has a `tool_result` in the transcript.
        case resolved
        /// The matching `tool_use` is in the transcript and still waiting for a `tool_result`.
        case pending(toolUseID: String, scannedOffset: Int)
        /// No matching `tool_use` was found in the tail yet (for example, before flush or after input rewrite).
        case unknown(scannedOffset: Int)
    }

    private let path: String
    private let call: AgentToolCall
    private let promptID: String?
    private let started: Date
    private var pendingToolUseID: String?
    private var scannedOffset: Int

    /// Maximum bytes read from the tail on the initial backwards scan.
    private static let tailLimit = 4 * 1024 * 1024
    /// Grace window before hook launch for a `tool_result` written right as the hook process started (for example,
    /// T3 Code auto-denying a removal safety check before the hook binary finished booting). Kept under a model
    /// round-trip so an earlier identical call in the same prompt can't hide a retry before its `tool_use` flushes.
    private static let preStartAllowance: TimeInterval = 0.5
    /// Maximum age for matching a pending `tool_use` before hook start.
    private static let pendingUseWindow: TimeInterval = 60
    private static let toolResultMarker = Data(#""tool_result""#.utf8)
    private static let toolUseMarker = Data(#""tool_use""#.utf8)
    private static let blobTypeMarker = Data("api-request-blob".utf8)
    private static let isoWithFraction = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let isoWithoutFraction = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    /// Resolves the JSONL transcript file for a Claude Code hook payload. Subagent hooks other than `SubagentStop`
    /// carry `agent_id` and the main session's `transcript_path` instead of `agent_transcript_path`, and write their
    /// tool calls under `<session>/subagents/agent-<agent_id>.jsonl`.
    static func transcriptPath(from fields: [String: ConfigurationValue]) -> String? {
        if case let .string(path)? = fields["agent_transcript_path"], !path.isEmpty { return path }
        guard case let .string(main)? = fields["transcript_path"], !main.isEmpty else { return nil }
        if case let .string(agentID)? = fields["agent_id"], !agentID.isEmpty,
           !agentID.contains("/"), !agentID.contains(".."), main.hasSuffix(".jsonl") {
            let folder = String(main.dropLast(".jsonl".count))
            let fileName = agentID.hasPrefix("agent-") ? "\(agentID).jsonl" : "agent-\(agentID).jsonl"
            return "\(folder)/subagents/\(fileName)"
        }
        return main
    }

    init(path: String, call: AgentToolCall, promptID: String?, started: Date, initial: InitialState) {
        self.path = path
        self.call = call
        self.promptID = promptID
        self.started = started
        switch initial {
        case .resolved:
            pendingToolUseID = nil
            scannedOffset = 0
        case let .pending(id, offset):
            pendingToolUseID = id
            scannedOffset = offset
        case let .unknown(offset):
            pendingToolUseID = nil
            scannedOffset = offset
        }
    }

    /// Scans the tail of `path` backwards to find the latest `tool_use` matching `call` and whether its `tool_result`
    /// has already been written.
    static func inspect(_ path: String, call: AgentToolCall, promptID: String?, started: Date) -> InitialState {
        guard let data = try? Data(contentsOf: URL(filePath: path), options: .alwaysMapped), !data.isEmpty else {
            return .unknown(scannedOffset: 0)
        }
        let scanStart = max(data.startIndex, data.endIndex - tailLimit)
        let completeOffset = data.lastIndex(of: 10).map { $0 + 1 } ?? 0
        let nameMarker = Data(call.name.utf8)
        let earliestResult = started.addingTimeInterval(-preStartAllowance)
        var resolvedResults: [String: (promptID: String?, timestamp: Date?)] = [:]
        var cursor = data.endIndex
        while cursor > scanStart {
            let lineEnd = cursor
            let newline = data[scanStart..<lineEnd].lastIndex(of: 10)
            let lineStart = newline.map { $0 + 1 } ?? scanStart
            cursor = newline ?? scanStart
            // Skip a truncated partial line at the start of the tail window.
            if lineStart == scanStart, scanStart > data.startIndex { continue }
            guard lineEnd > lineStart else { continue }
            let line = data[lineStart..<lineEnd]
            if isBlobLine(line) { continue }
            let hasResult = line.range(of: toolResultMarker) != nil
            let hasUse = line.range(of: toolUseMarker) != nil && line.range(of: nameMarker) != nil
            guard hasResult || hasUse, let entry = try? JSONDecoder().decode(TranscriptEntry.self, from: line) else { continue }
            if entry.type == "user", let blocks = entry.message?.blocks {
                let ts = parseTimestamp(entry.timestamp)
                for block in blocks where block.type == "tool_result" {
                    if let id = block.toolUseID { resolvedResults[id] = (entry.promptId, ts) }
                }
            } else if entry.type == "assistant", let blocks = entry.message?.blocks {
                let matches = blocks.filter { $0.type == "tool_use" && $0.name == call.name && $0.input == call.input }
                guard !matches.isEmpty else { continue }
                let entryTS = parseTimestamp(entry.timestamp)
                let matchIDs = matches.compactMap(\.id)
                guard !matchIDs.isEmpty else { continue }
                let unresolved = matchIDs.filter { resolvedResults[$0] == nil }
                if matches.count == 1, let id = unresolved.first {
                    if let entryTS, abs(started.timeIntervalSince(entryTS)) > pendingUseWindow {
                        return .unknown(scannedOffset: completeOffset)
                    }
                    return .pending(toolUseID: id, scannedOffset: completeOffset)
                }
                if !unresolved.isEmpty {
                    // Several identical calls in the same message can't be distinguished without `tool_use_id` in the
                    // hook payload; stay unbound until every matching call has a result.
                    return .unknown(scannedOffset: completeOffset)
                }
                let results = matchIDs.compactMap { resolvedResults[$0] }
                if let latest = results.max(by: { ($0.timestamp ?? .distantPast) < ($1.timestamp ?? .distantPast) }) {
                    if let promptID, let resultPrompt = latest.promptID, resultPrompt != promptID {
                        return .unknown(scannedOffset: completeOffset)
                    }
                    if let ts = latest.timestamp ?? entryTS, ts < earliestResult {
                        return .unknown(scannedOffset: completeOffset)
                    }
                    return .resolved
                }
            }
        }
        return .unknown(scannedOffset: completeOffset)
    }

    /// Checks whether the transcript has grown with a `tool_result` for this request. Costs one `stat` when unchanged.
    mutating func isResolved() -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attributes[.size] as? NSNumber)?.intValue,
              size > scannedOffset else { return false }
        if let id = pendingToolUseID {
            guard let handle = FileHandle(forReadingAtPath: path) else { return false }
            defer { try? handle.close() }
            guard (try? handle.seek(toOffset: UInt64(scannedOffset))) != nil,
                  let chunk = try? handle.readToEnd(), !chunk.isEmpty,
                  let lastNewline = chunk.lastIndex(of: 10) else { return false }
            let complete = chunk[..<lastNewline]
            scannedOffset += lastNewline + 1
            let idMarker = Data(id.utf8)
            guard complete.range(of: idMarker) != nil, complete.range(of: Self.toolResultMarker) != nil else { return false }
            for line in complete.split(separator: 10) where line.range(of: idMarker) != nil && !Self.isBlobLine(line) {
                guard let entry = try? JSONDecoder().decode(TranscriptEntry.self, from: line),
                      entry.type == "user", let blocks = entry.message?.blocks else { continue }
                if blocks.contains(where: { $0.type == "tool_result" && $0.toolUseID == id }) { return true }
            }
            return false
        }
        switch Self.inspect(path, call: call, promptID: promptID, started: started) {
        case .resolved: return true
        case let .pending(id, offset):
            pendingToolUseID = id
            scannedOffset = offset
            return false
        case let .unknown(offset):
            scannedOffset = offset
            return false
        }
    }

    private static func isBlobLine(_ line: Data.SubSequence) -> Bool {
        line.prefix(64).range(of: blobTypeMarker) != nil
    }

    private static func parseTimestamp(_ text: String?) -> Date? {
        guard let text else { return nil }
        return (try? isoWithFraction.parse(text)) ?? (try? isoWithoutFraction.parse(text))
    }

    private struct TranscriptEntry: Decodable {
        let type: String?
        let timestamp: String?
        let promptId: String?
        let message: Message?

        struct Message: Decodable {
            let blocks: [Block]?

            enum CodingKeys: String, CodingKey { case content }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                // User messages can hold a plain string instead of an array of content blocks.
                blocks = try? container.decode([Block].self, forKey: .content)
            }
        }

        struct Block: Decodable {
            let type: String?
            let id: String?
            let name: String?
            let input: ConfigurationValue?
            let toolUseID: String?

            enum CodingKeys: String, CodingKey {
                case type, id, name, input
                case toolUseID = "tool_use_id"
            }
        }
    }
}
