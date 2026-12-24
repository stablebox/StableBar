import Foundation

/// Asks the request's writer, one of the user's own command-line tools, for a widget's files, with its sign-in, without
/// tools and without saving a session. Returns its answer, a JSON object. `previous` is the version the request changes,
/// and `onDraft` gets the answer so far while it's being written.
@Sendable func askForWidget(_ request: DescribeWidgetStateMachine.Request, changing previous: DescribedWidgets.Previous?,
                            correcting refusal: DescribeWidgetStateMachine.Refusal?,
                            onDraft: @escaping @MainActor @Sendable (DescribedWidgetDraft) async -> Void) async throws -> String {
    guard let tool = request.writer.tool else { throw CommandFailure(message: "\(request.writer.name) isn’t installed.") }
    let prompt = try await widgetPrompt(request, changing: previous, correcting: refusal)
    switch request.writer {
    case .claude: return try await askClaudeCode(prompt, tool: tool, model: request.model, effort: request.effort, onDraft: onDraft)
    case .codex: return try await askCodex(prompt, tool: tool, model: request.model, effort: request.effort, onDraft: onDraft)
    case .antigravity: return try await askAntigravity(prompt, tool: tool, model: antigravityModel(request.model, request.effort), onDraft: onDraft)
    case .chat: preconditionFailure("A chat app is asked by the person.")
    }
}

/// What the request's writer expects to build, in a sentence or two from its quickest model, since the chosen one can think
/// for minutes before its first word. Nil for Codex, which starts within seconds.
@Sendable func firstIdea(_ request: DescribeWidgetStateMachine.Request, changing previous: DescribedWidgets.Previous?) async throws -> String? {
    guard [.claude, .antigravity].contains(request.writer), let tool = request.writer.tool else { return nil }
    let role = """
        Another assistant is working on the request below: a widget for the person's bar on their Mac. While they wait, tell them in one \
        or two short sentences what they will most likely get and where its values come from. For an error, say what most likely causes it. \
        Say it when they have to do something themselves, such as enter an API key. Write in the language of their request, or of \
        the widget when they wrote none, in plain words, without a greeting, a list, file names or code. Use no tools.
        """
    let prompt = try await widgetPrompt(request, changing: previous, correcting: nil)
    let output: Data
    if request.writer == .claude {
        output = try await runCommand(tool.path, arguments: claudeCodeArguments(model: "haiku") + ["--system-prompt", role, "--", prompt], timeout: 60,
                                      environment: WidgetWriter.environment, directory: FileManager.default.homeDirectoryForCurrentUser.path)
    } else {
        let model = antigravityModel(request.model, request.effort.map { _ in .low }).map { ["--model", $0] } ?? []
        output = try await runCommand(tool.path, arguments: antigravityArguments([role, prompt]) + model, timeout: 60,
                                      environment: WidgetWriter.environment, directory: FileManager.default.temporaryDirectory.path)
    }
    let idea = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return idea.isEmpty ? nil : idea
}

/// How StableBar's widgets work, which every writer gets.
private var guide: URL { Bundle.main.url(forResource: "describe-widget", withExtension: "md")! }

/// What a chat app needs to write a widget, to paste into it.
func chatPrompt(_ request: DescribeWidgetStateMachine.Request, changing previous: DescribedWidgets.Previous?,
                correcting refusal: DescribeWidgetStateMachine.Refusal?) async throws -> String {
    let form = "Answer with one JSON object in a code block and nothing else. Its properties are texts, in this order: "
        + DescribedWidgetFiles.Field.allCases.map { "\($0.rawValue) (\($0.about))" }.joined(separator: "; ") + "."
    // The rest is in the same chat already.
    if let refusal { return "StableBar refused that answer. Its error was:\n\(refusal.error)\nReturn every file again, corrected. \(form)" }
    let guide = guide
    return try await [BlockingWork.run { try String(contentsOf: guide, encoding: .utf8) },
                      widgetPrompt(request, changing: previous, correcting: nil), form].joined(separator: "\n\n")
}

private func widgetPrompt(_ request: DescribeWidgetStateMachine.Request, changing previous: DescribedWidgets.Previous?,
                          correcting refusal: DescribeWidgetStateMachine.Refusal?) async throws -> String {
    var parts = ["This Mac runs macOS \(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)."]
    let words = (request.earlier.map(\.text) + [request.text]).joined(separator: "\n")
    parts += try await BlockingWork.run { try namedApps(in: words).map(\.summary) }
    if let previous {
        parts.append("This is the widget you wrote:\n\(try json(previous.files))")
        if !previous.emptySecrets.isEmpty {
            parts.append("The person hasn't entered these under Settings on the widget's page: \(previous.emptySecrets.joined(separator: ", ")).")
        }
    }
    for exchange in request.earlier {
        parts.append("The person asked:\n\(exchange.text.isEmpty ? "Fix it." : exchange.text)\nYou gave no files and replied:\n\(exchange.reply)")
    }
    if let error = request.error {
        parts.append("On the person's bar it stopped with this error:\n\(error)")
        if request.text.isEmpty {
            parts.append("Fix what causes it and return every file again, or reply when only the person can. Leave everything else as it is.")
        } else {
            parts.append("The person says:\n\(request.text)\nReply, or do that, fix the error and return every file again. Leave everything else as it is.")
        }
    } else if previous != nil {
        if let part = request.part {
            parts.append("The person points at one part of it, which they see as “\(part.name)”. This is its block in config.json:\n\(try json(part.block))")
        }
        parts.append("Change it as follows and return every file again. Leave everything else as it is:\n\(request.text)")
    } else {
        parts.append(request.text)
    }
    if let refusal {
        parts.append("StableBar refused your last answer:\n\(refusal.answer)")
        parts.append("Its error was:\n\(refusal.error)\nReturn every file again, corrected.")
    }
    return parts.joined(separator: "\n\n")
}

private func json(_ value: some Encodable) throws -> String { String(decoding: try JSONEncoder().encode(value), as: UTF8.self) }

/// An answer as its pieces arrive.
struct DescribedWidgetAnswer {
    private var text = ""
    private var shown: ContinuousClock.Instant?

    /// The draft with `piece`, at most ten times a second, however small the pieces are.
    mutating func add(_ piece: String) -> DescribedWidgetDraft? {
        text += piece
        let now = ContinuousClock.now
        if let shown, now - shown < .milliseconds(100) { return nil }
        shown = now
        return DescribedWidgetDraft(text)
    }
}

// MARK: Claude Code

private func askClaudeCode(_ prompt: String, tool: URL, model: String?, effort: WidgetWriter.Effort?,
                           onDraft: @MainActor @Sendable (DescribedWidgetDraft) async -> Void) async throws -> String {
    let arguments = claudeCodeArguments(model: model ?? "sonnet") + ["--output-format", "stream-json", "--verbose", "--include-partial-messages",
                                                                     "--json-schema", DescribedWidgetFiles.schema, "--system-prompt-file", guide.path]
        + (effort.map { ["--effort", $0.rawValue] } ?? []) + ["--", prompt]
    var stream = ClaudeCodeStream()
    do {
        for try await line in commandLines(tool.path, arguments: arguments, timeout: 900, environment: WidgetWriter.environment,
                                           directory: FileManager.default.homeDirectoryForCurrentUser.path, keepsEveryLine: true) {
            if let draft = try stream.read(line.stdout) { await onDraft(draft) }
        }
    } catch where stream.result != nil {
        // It exits with an error after it said what went wrong, such as a missing sign-in.
    }
    try Task.checkCancellation()
    return try stream.answer()
}

private func claudeCodeArguments(model: String) -> [String] {
    ["-p", "--model", model, "--tools", "", "--setting-sources", "", "--strict-mcp-config", "--disable-slash-commands", "--no-session-persistence"]
}

/// What `claude --output-format stream-json` prints, one line at a time.
struct ClaudeCodeStream {
    private struct Line: Decodable {
        struct Event: Decodable {
            struct Delta: Decodable {
                let json: String?
                enum CodingKeys: String, CodingKey { case json = "partial_json" }
            }
            let type: String
            let delta: Delta?
        }
        let type: String
        let event: Event?
        /// How much it has thought so far, while it thinks.
        let thoughts: Int?
        enum CodingKeys: String, CodingKey { case type, event, thoughts = "estimated_tokens" }
    }

    struct Result: Decodable {
        let text: String?
        let answer: ConfigurationValue?
        enum CodingKeys: String, CodingKey { case text = "result", answer = "structured_output" }
    }

    private(set) var result: Result?
    private var draft = DescribedWidgetAnswer()

    mutating func read(_ data: Data) throws -> DescribedWidgetDraft? {
        let line = try JSONDecoder().decode(Line.self, from: data)
        if line.type == "result" { result = try JSONDecoder().decode(Result.self, from: data) }
        // It starts over when its first answer doesn't match the schema.
        if line.event?.type == "content_block_start" { draft = DescribedWidgetAnswer() }
        if let thoughts = line.thoughts {
            var thinking = DescribedWidgetDraft()
            thinking.thoughts = thoughts
            return thinking
        }
        return line.event?.delta?.json.flatMap { draft.add($0) }
    }

    func answer() throws -> String {
        guard let answer = result?.answer else { throw CommandFailure(message: "Claude Code: \(result?.text ?? "No widget came back.")") }
        return String(decoding: try JSONEncoder().encode(answer), as: UTF8.self)
    }
}

// MARK: Codex

/// Codex's app server is the only way to see its answer while it's written.
private func askCodex(_ prompt: String, tool: URL, model: String?, effort: WidgetWriter.Effort?,
                      onDraft: @escaping @MainActor @Sendable (DescribedWidgetDraft) async -> Void) async throws -> String {
    let instructions = try await BlockingWork.run { [guide] in try String(contentsOf: guide, encoding: .utf8) }
    let off = ["shell_tool", "unified_exec", "apps", "plugins", "browser_use", "browser_use_external", "computer_use", "image_generation",
               "multi_agent", "hooks", "memories", "goals", "tool_suggest", "sleep_tool"].flatMap { ["--disable", $0] }
    return try await CodexServer.run(tool, arguments: ["-c", #"web_search="disabled""#] + off, environment: WidgetWriter.environment,
                                     timeout: .seconds(900)) { server in
        let settings = try JSONDecoder().decode(CodexReply<CodexSettings>.self, from: await server.call("config/read")).result.config
        // Leaving out an MCP server of the person's keeps it, so each is turned off by name.
        let servers = Dictionary(uniqueKeysWithValues: (settings.servers ?? [:]).keys.map { ("mcp_servers.\($0).enabled", false) })
        let thread = try await server.call("thread/start", """
            {"ephemeral":true,"sandbox":"read-only","approvalPolicy":"never","cwd":\(json(FileManager.default.temporaryDirectory.path)),\
            "model":\(json(model)),"baseInstructions":\(json(instructions)),"config":\(json(servers))}
            """)
        let id = try JSONDecoder().decode(CodexReply<CodexThread>.self, from: thread).result.thread.id
        _ = try await server.call("turn/start", """
            {"threadId":\(json(id)),"effort":\(json(effort ?? .low)),"input":[{"type":"text","text":\(json(prompt))}],"outputSchema":\(DescribedWidgetFiles.schema)}
            """)
        var draft = DescribedWidgetAnswer(), answer: String?
        while let line = await server.next() {
            let event = try JSONDecoder().decode(CodexEvent.self, from: line)
            switch event.method {
            case "item/started":
                guard let item = event.params?.item, ["userMessage", "reasoning", "agentMessage"].contains(item.type) else {
                    throw CommandFailure(message: "Codex tried to use a tool, so StableBar stopped it.")
                }
                draft = DescribedWidgetAnswer()
            case "item/agentMessage/delta":
                if let next = draft.add(event.params?.delta ?? "") { await onDraft(next) }
            case "item/completed":
                if let text = event.params?.item?.text { answer = text }
            case "turn/completed":
                if let error = event.params?.turn?.error { throw CommandFailure(message: "Codex: \(error.message)") }
                guard let answer else { throw CommandFailure(message: "Codex: No widget came back.") }
                return answer
            default: break
            }
        }
        throw CommandFailure(message: "Codex stopped before it answered")
    }
}

private struct CodexThread: Decodable {
    struct Thread: Decodable { let id: String }
    let thread: Thread
}
private struct CodexSettings: Decodable {
    struct Config: Decodable {
        let servers: [String: ConfigurationValue]?
        enum CodingKeys: String, CodingKey { case servers = "mcp_servers" }
    }
    let config: Config
}
private struct CodexEvent: Decodable {
    struct Params: Decodable {
        struct Item: Decodable { let type: String; let text: String? }
        struct Turn: Decodable {
            struct Failure: Decodable { let message: String }
            let error: Failure?
        }
        let item: Item?
        let delta: String?
        let turn: Turn?
    }
    let method: String?
    let params: Params?
}

// MARK: Antigravity

/// With a JSON schema, Antigravity shows nothing until its answer is complete, so the prompt describes the form instead.
private func askAntigravity(_ prompt: String, tool: URL, model: String?,
                            onDraft: @MainActor @Sendable (DescribedWidgetDraft) async -> Void) async throws -> String {
    let instructions = try await BlockingWork.run { [guide] in try String(contentsOf: guide, encoding: .utf8) }
    let form = "Answer with only this JSON object, whose properties are all texts, in the order of this schema, and use no tools:\n"
        + DescribedWidgetFiles.schema
    let arguments = antigravityArguments([instructions, prompt, form]) + ["--output-format", "stream-json", "--print-timeout", "900s"]
        + (model.map { ["--model", $0] } ?? [])
    var draft = DescribedWidgetAnswer(), result: AntigravityLine.Result?
    do {
        for try await line in commandLines(tool.path, arguments: arguments, timeout: 910, environment: WidgetWriter.environment,
                                           directory: FileManager.default.temporaryDirectory.path, keepsEveryLine: true) {
            let line = try JSONDecoder().decode(AntigravityLine.self, from: line.stdout)
            if let next = line.step?.text.flatMap({ draft.add($0) }) { await onDraft(next) }
            result = line.result ?? result
        }
    } catch where result?.error != nil {
        // It exits with an error after it said what went wrong.
    }
    try Task.checkCancellation()
    guard let answer = result?.response, result?.error == nil else {
        throw CommandFailure(message: "Antigravity: \(result?.error ?? "No widget came back.")")
    }
    return answer
}

/// Antigravity names a model with its effort.
private func antigravityModel(_ model: String?, _ effort: WidgetWriter.Effort?) -> String? {
    model.map { [$0, effort?.rawValue].compactMap { $0 }.joined(separator: "-") }
}

private func antigravityArguments(_ prompt: [String]) -> [String] {
    let denied = #"{"permissions":{"deny":["command(*)","read_file(*)","write_file(*)","read_url(*)","execute_url(*)","mcp(*)"]}}"#
    return ["-p", prompt.joined(separator: "\n\n"), "--disable-slash-commands", "--settings", denied]
}

private struct AntigravityLine: Decodable {
    struct Step: Decodable {
        let text: String?
        enum CodingKeys: String, CodingKey { case text = "text_delta" }
    }
    struct Result: Decodable { let response: String?; let error: String? }
    let step: Step?
    let result: Result?
    enum CodingKeys: String, CodingKey { case step = "step_update", result }
}
