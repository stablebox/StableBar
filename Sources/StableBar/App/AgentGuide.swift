import Foundation

/// The user guide that ships in the app, which `StableBar guide` prints for a coding agent. Unlike the pages on GitHub, it
/// describes the version that's installed.
struct AgentGuide {
    /// Where an agent starts: how to change the bar, and the topics.
    let start: URL
    /// The pages of `docs`.
    let pages: URL
    let schema: URL
    let version: String
    let executable: String

    /// Nil outside the app bundle, such as for the binary `swift build` leaves.
    static var bundled: AgentGuide? {
        // When a symbolic link runs the app, such as a `stablebar` on the `PATH`, Bundle.main is the link's folder.
        guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath(),
              let app = Bundle(url: executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()),
              let start = app.url(forResource: "guide", withExtension: "md"),
              let pages = app.url(forResource: "docs", withExtension: nil),
              let schema = app.url(forResource: "stablebar.schema", withExtension: "json") else { return nil }
        return AgentGuide(start: start, pages: pages, schema: schema, version: MacFacts.name(AppVersion(bundle: app)), executable: executable.path)
    }

    /// What `StableBar guide` prints for `words`: a topic and a section, or a link from one of the pages, such as
    /// `styling.md#states`. Without any, the start page.
    func text(for words: [String], configuration: URL, barAnswers: Bool,
              environment: [String: String] = ProcessInfo.processInfo.environment) throws -> String {
        guard let first = words.first else {
            return try startPage(configuration: configuration, barAnswers: barAnswers, environment: environment)
        }
        let link = first.split(separator: "#", maxSplits: 1)
        let topic = link.first.map { $0.hasSuffix(".md") ? String($0.dropLast(3)) : String($0) } ?? ""
        let section = (link.dropFirst().map(String.init) + words.dropFirst()).joined(separator: " ")
        if topic == "schema" { return try schemaText(section) }
        let topics = try topics().map(\.name)
        guard topics.contains(topic) else {
            throw CommandFailure(message: "The guide has no topic “\(topic)”. It has: \((topics + ["schema"]).joined(separator: ", ")).")
        }
        let page = try page(topic)
        return section.isEmpty ? page : try Self.section(section, of: page, topic: topic)
    }

    private func startPage(configuration: URL, barAnswers: Bool, environment: [String: String]) throws -> String {
        // Without --config, a command reads the configuration STABLEBAR_CONFIG names.
        let isDefault = environment["STABLEBAR_CONFIG"] == nil
            && configuration.standardizedFileURL == LaunchCommand.configurationURL.standardizedFileURL
        let command = Self.word(executable) + (isDefault ? "" : " --config \(Self.word(configuration.path))")
        let topics = try topics().map { topic in
            let sections = Self.headings(try page(topic.name)).filter { $0.level == 2 }.map(\.title)
            return "- `\(topic.name)`: \(topic.covers)." + (sections.isEmpty ? "" : " Sections: \(sections.joined(separator: "; "))")
        } + ["- `schema`: every property of the configuration, as JSON Schema. Without a name, it lists the names."]
        let values = [
            "version": version,
            "command": command,
            "configuration": configuration.path,
            "bar": barAnswers ? "StableBar is running with it." : "No running bar answered: StableBar isn't running with it, or your sandbox hides it.",
            "topics": topics.joined(separator: "\n"),
            "pages": pages.path
        ]
        return values.reduce(try String(contentsOf: start, encoding: .utf8)) { $0.replacingOccurrences(of: "{{\($1.key)}}", with: $1.value) }
    }

    /// The pages the guide's own table lists, in its order, with what each covers.
    func topics() throws -> [(name: String, covers: String)] {
        try page("README").split(separator: "\n").compactMap { row in
            try /\| \[.+\]\((.+)\.md\) \| (.+) \|/.wholeMatch(in: row).map { (String($0.1), String($0.2)) }
        }
    }

    private func page(_ name: String) throws -> String {
        try String(contentsOf: pages.appending(path: "\(name).md"), encoding: .utf8)
    }

    /// The definition or top-level property `name`, or without one the top level and the names of the definitions: the whole
    /// schema is more than an agent reads of one command's output.
    private func schemaText(_ name: String) throws -> String {
        var document = try JSONDecoder().decode([String: ConfigurationValue].self, from: Data(contentsOf: schema))
        guard case let .object(definitions)? = document["definitions"], case let .object(properties)? = document["properties"] else {
            throw CommandFailure(message: "\(schema.path) isn’t StableBar’s schema.")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if name.isEmpty {
            document["definitions"] = .array(definitions.keys.sorted().map(ConfigurationValue.string))
            return String(decoding: try encoder.encode(document), as: UTF8.self)
        }
        guard let part = definitions[name] ?? properties[name] else {
            throw CommandFailure(message: "The schema has no “\(name)”. It has: \(Set(definitions.keys).union(properties.keys).sorted().joined(separator: ", ")).")
        }
        return String(decoding: try encoder.encode(part), as: UTF8.self)
    }

    /// The heading called `name`, as it's written or as a link names it, and everything under it.
    private static func section(_ name: String, of page: String, topic: String) throws -> String {
        let headings = headings(page)
        guard let index = headings.firstIndex(where: { anchor($0.title) == anchor(name) }) else {
            let titles = headings.filter { $0.level > 1 }.map(\.title)
            let list = titles.isEmpty ? "It has none." : "It has: \(titles.joined(separator: "; "))."
            throw CommandFailure(message: "“\(topic)” has no section “\(name)”. \(list)")
        }
        let end = headings[(index + 1)...].first { $0.level <= headings[index].level }?.start ?? page.endIndex
        return page[headings[index].start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func headings(_ page: String) -> [(title: String, level: Int, start: String.Index)] {
        // A comment in a shell example starts with # too.
        var inCode = false
        return page.split(separator: "\n").compactMap { line in
            if line.drop(while: \.isWhitespace).hasPrefix("```") { inCode.toggle() }
            let level = line.prefix { $0 == "#" }.count
            guard !inCode, level > 0, line.dropFirst(level).first == " " else { return nil }
            return (String(line.dropFirst(level + 1)), level, line.startIndex)
        }
    }

    /// What GitHub calls a heading in a link.
    private static func anchor(_ title: String) -> String {
        title.lowercased().filter { $0.isLetter || $0.isNumber || " -_".contains($0) }.replacingOccurrences(of: " ", with: "-")
    }

    /// `text` as one word of a shell command, quoted only when it has to be.
    private static func word(_ text: String) -> String {
        text.allSatisfy { $0.isLetter || $0.isNumber || "/._-".contains($0) } ? text : CommandLineTool.quoted(text)
    }
}
