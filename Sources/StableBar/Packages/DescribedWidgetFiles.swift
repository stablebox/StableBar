import Foundation

/// The files of a widget's package, as its writer answers with them.
struct DescribedWidgetFiles: Codable, Equatable, Sendable {
    /// What an answer holds, in the order it's written, so the person sees a note before each long part.
    enum Field: String, CaseIterable, Decodable, Sendable {
        case reply, plan, package, layoutNote, config, sample, scriptNote, script, summary

        var about: String {
            switch self {
            case .reply: "For the person, in place of a widget: what they need to do themselves, or one question only they can answer. Empty when you give the files"
            case .plan: "For the person, in one or two short sentences: what you build or change, where its values come from, and what you assumed or don't know"
            case .package: "The whole of package.json"
            case .layoutNote: "For the person, in at most 12 words: how it looks on the bar and in its popup"
            case .config: "The whole of config.json"
            case .sample: "The whole of sample.json"
            case .scriptNote: "For the person, in at most 12 words: how the script gets its values, or empty without one"
            case .script: "The whole of widget.sh, or empty when the widget needs no script"
            case .summary: "What you fixed, or empty when you weren't asked to fix an error"
            }
        }
    }

    /// `package.json`, `config.json` and `sample.json`.
    let package: String
    let config: String
    let sample: String
    /// `widget.sh`, or empty for a widget without a script.
    let script: String
    /// What its writer said instead of writing the files, about them, and what it fixed. Nil for files read from a package.
    var reply: String?
    var plan: String?
    var summary: String?

    /// Whether the script is one for zsh, which assistants wrote before the Store took described widgets: its CI runs
    /// ShellCheck, which can't read zsh.
    var isZsh: Bool { script.prefix { $0 != "\n" }.contains("zsh") }

    /// Written by hand, since writers follow the order of its properties and `JSONEncoder` keeps none.
    static let schema: String = {
        let names = Field.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
        let properties = Field.allCases.map { #""\#($0.rawValue)":{"type":"string","description":"\#($0.about)"}"# }.joined(separator: ",")
        return #"{"type":"object","additionalProperties":false,"required":[\#(names)],"properties":{\#(properties)}}"#
    }()

    /// Reads an answer, a JSON object that can have words or a code block around it.
    init(answer: String) throws {
        guard let start = answer.firstIndex(of: "{"), let end = answer.lastIndex(of: "}"), start < end else {
            throw CommandFailure(message: "The answer has no JSON object.")
        }
        do {
            self = try JSONDecoder().decode(Self.self, from: Data(answer[start...end].utf8))
        } catch {
            throw CommandFailure(message: "The answer isn’t the JSON object asked for: \(errorMessage(error))")
        }
    }

    init(package: String, config: String, sample: String, script: String) {
        self.package = package
        self.config = config
        self.sample = sample
        self.script = script
    }
}

/// What a version of a described widget was asked for, in a file of its package.
struct DescribedWidgetRequest: Codable, Sendable {
    static let fileName = "described.json"

    /// The person's words, or its writer's for a fix they asked for with a click.
    let text: String
    /// The version it changed. Nil for the first.
    let changing: String?
    /// The name of the part the text is about.
    var part: String?
    var isFix: Bool?
    /// Whether it came in a file from someone else.
    var isShared: Bool?
    /// The name of its writer and what that said about it.
    var writer: String?
    var plan: String?
}

/// An answer that's still being written.
struct DescribedWidgetDraft: Equatable, Sendable {
    private(set) var finished: [DescribedWidgetFiles.Field: String] = [:]
    /// The field being written, and its text so far.
    private(set) var writing: DescribedWidgetFiles.Field?
    private(set) var text = ""
    /// About how many tokens its writer has thought before it started, when it tells.
    var thoughts = 0

    /// The field being written, or the next one. Nil once it's complete.
    var next: DescribedWidgetFiles.Field? { writing ?? DescribedWidgetFiles.Field.allCases.first { finished[$0] == nil } }

    /// `answer` is the start of an object of strings, cut anywhere.
    init(_ answer: String = "") {
        let bytes = Array(answer.drop { $0 != "{" }.utf8)
        var name: String?, start: Int?, escape = 0, index = 0
        func string(_ range: Range<Int>) -> String? { try? JSONDecoder().decode(String.self, from: Data(bytes[range] + [UInt8(ascii: "\"")])) }
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "\\") {
                escape = index
                index += 1
            } else if bytes[index] == UInt8(ascii: "\"") {
                if let from = start {
                    let string = string(from..<index) ?? ""
                    // Names and values take turns.
                    if let field = name {
                        if let field = DescribedWidgetFiles.Field(rawValue: field) { finished[field] = string }
                        name = nil
                    } else {
                        name = string
                    }
                    start = nil
                } else {
                    start = index
                }
            }
            index += 1
        }
        guard let start, let field = name.flatMap(DescribedWidgetFiles.Field.init) else { return }
        writing = field
        // It can end inside an escape such as `\u00fc`.
        text = string(start..<bytes.count) ?? (escape > start ? string(start..<escape) : nil) ?? ""
    }
}

extension DescribedWidgetFiles {
    init(in directory: URL) throws {
        func text(_ name: String) throws -> String { try String(contentsOf: directory.appending(path: name), encoding: .utf8) }
        package = try text("package.json")
        config = try text("config.json")
        sample = try text("sample.json")
        script = FileManager.default.fileExists(atPath: directory.appending(path: "widget.sh").path) ? try text("widget.sh") : ""
    }

    /// The files with every interval at least as long as StableBar lets a described widget have, whatever was asked for.
    func slowedDown() throws -> DescribedWidgetFiles {
        guard case .object(var document) = try JSONDecoder().decode(ConfigurationValue.self, from: Data(config.utf8)) else { return self }
        let hosts = try JSONDecoder().decode([String: ConfigurationValue].self, from: Data(package.utf8))["hosts"]?.decoded([String].self) ?? []
        var isSlower = false
        func slowDown(_ value: ConfigurationValue) -> ConfigurationValue {
            guard case .object(var object) = value, case let .string(type)? = object["type"],
                  let interval = try? object["interval"]?.decoded(Double.self) else { return value }
            let least = DescribedWidgets.leastInterval(of: type, hosts: hosts)
            guard interval < least else { return value }
            isSlower = true
            object["interval"] = .number(least)
            return .object(object)
        }
        if case let .array(widgets)? = document["widgets"] { document["widgets"] = .array(widgets.map(slowDown)) }
        if case let .object(providers)? = document["providers"] { document["providers"] = .object(providers.mapValues(slowDown)) }
        guard isSlower else { return self }
        var files = DescribedWidgetFiles(package: package, config: String(decoding: try configurationData(document), as: UTF8.self), sample: sample, script: script)
        files.plan = plan
        files.summary = summary
        return files
    }

    /// Writes the package into `directory` as `version`, with what it was asked for.
    func write(to directory: URL, version: String, request: DescribedWidgetRequest) throws {
        var manifest = try JSONDecoder().decode([String: ConfigurationValue].self, from: Data(package.utf8))
        manifest["version"] = .string(version)
        manifest["entry"] = .string("config.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try configurationData(manifest).write(to: directory.appending(path: "package.json"))
        try Data(config.utf8).write(to: directory.appending(path: "config.json"))
        try Data(sample.utf8).write(to: directory.appending(path: "sample.json"))
        try JSONEncoder().encode(request).write(to: directory.appending(path: DescribedWidgetRequest.fileName))
        if !script.isEmpty {
            let file = directory.appending(path: "widget.sh")
            try Data(script.utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
    }

    /// Throws what keeps the package in `directory` from being a described widget, in words its writer can act on.
    /// `id` is the widget it changes, and `taken` the IDs a new one can't have.
    func check(_ package: WidgetPackageInspection, id: String?, taken: Set<String>) throws {
        let manifest = package.manifest
        if let id {
            guard manifest.id == id else { throw CommandFailure(message: "package.json: Keep the id \(id).") }
        } else {
            guard manifest.id.wholeMatch(of: /my-[a-z0-9-]+/) != nil else {
                throw CommandFailure(message: "package.json: The id needs to be my- and then lowercase letters, digits and dashes.")
            }
            guard !taken.contains(manifest.id) else { throw CommandFailure(message: "package.json: The id \(manifest.id) is taken. Choose another.") }
        }
        guard package.widgets.map(\.id) == [manifest.id] else {
            throw CommandFailure(message: "config.json: It needs exactly one widget, with the id \(manifest.id).")
        }
        guard !script.isEmpty || !package.commands.contains(where: { $0.contains("widget.sh") }) else {
            throw CommandFailure(message: "widget.sh: It can’t be empty, since config.json runs it.")
        }
        guard !package.providers.values.contains(where: { $0.type == DataSourceType.stream.name }) else {
            throw CommandFailure(message: "config.json: Use a script widget with an interval in place of a stream provider.")
        }
        try package.checkSample()
    }
}
