import Foundation

/// Snippets and quicklinks exported from Raycast or Alfred, as the palette's snippets and commands.
struct PaletteImport {
    var snippets: [PaletteSnippetConfiguration] = []
    var commands: [PaletteCommandConfiguration] = []
    /// The placeholders the palette doesn't fill in, by snippet or command, such as “Signature” uses {uuid}.
    var unsupported: [String] = []

    /// Reads Raycast's snippets or quicklinks export, a JSON array, or Alfred's `.alfredsnippets`, a zip of JSON files.
    static func read(_ file: URL) async throws -> PaletteImport {
        guard file.pathExtension == "alfredsnippets" else { return try raycast(Data(contentsOf: file)) }
        let folder = FileManager.default.temporaryDirectory.appending(path: "StableBar-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try await runCommand("/usr/bin/ditto", arguments: ["-x", "-k", file.path, folder.path])
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return try alfred(files.map { try Data(contentsOf: $0) },
                          info: FileManager.default.contents(atPath: folder.appending(path: "info.plist").path))
    }

    private struct RaycastItem: Decodable {
        let name: String
        let text: String?
        let keyword: String?
        let link: String?
    }

    /// Raycast's export: snippets have `text` and `keyword`, quicklinks a `link`.
    static func raycast(_ data: Data) throws -> PaletteImport {
        var result = PaletteImport()
        for item in try JSONDecoder().decode([RaycastItem].self, from: data) {
            if let link = item.link {
                result.addQuicklink(item.name, link: link)
            } else if let text = item.text {
                result.addSnippet(item.name, text: text, keyword: item.keyword)
            } else {
                throw CommandFailure(message: "“\(item.name)” is neither a Raycast snippet nor a quicklink.")
            }
        }
        return result
    }

    private struct AlfredFile: Decodable {
        struct Snippet: Decodable {
            let name: String
            let snippet: String
            let keyword: String
        }
        let alfredsnippet: Snippet
    }

    private struct AlfredInfo: Decodable {
        let snippetkeywordprefix: String?
        let snippetkeywordsuffix: String?
    }

    /// Alfred's snippets, one JSON file each, whose keywords get the collection's prefix and suffix from `info.plist`.
    static func alfred(_ files: [Data], info: Data?) throws -> PaletteImport {
        let affixes = try info.map { try PropertyListDecoder().decode(AlfredInfo.self, from: $0) }
        var result = PaletteImport()
        for file in files {
            let snippet = try JSONDecoder().decode(AlfredFile.self, from: file).alfredsnippet
            let keyword = snippet.keyword.isEmpty ? nil
                : (affixes?.snippetkeywordprefix ?? "") + snippet.keyword + (affixes?.snippetkeywordsuffix ?? "")
            result.addSnippet(snippet.name, text: snippet.snippet, keyword: keyword)
        }
        return result
    }

    private mutating func addSnippet(_ name: String, text: String, keyword: String?) {
        snippets.append(PaletteSnippetConfiguration(name: name, text: text, keyword: keyword == "" ? nil : keyword))
        report(name, text, supported: ["date", "time", "datetime", "clipboard", "cursor"])
    }

    /// A link to a file or folder opens it; Raycast's arguments become the text the palette asks for.
    private mutating func addQuicklink(_ name: String, link: String) {
        let link = link.replacing(/\{(argument( [^{}]*)?|query)\}/, with: "{query}")
        commands.append(link.hasPrefix("/") || link.hasPrefix("~")
                        ? PaletteCommandConfiguration(title: name, open: link) : PaletteCommandConfiguration(title: name, url: link))
        report(name, link, supported: ["query", "selection"])
    }

    private mutating func report(_ name: String, _ text: String, supported: Set<String>) {
        var found: [String] = []
        for match in text.matches(of: /\{([A-Za-z][^{}\n]*)\}/) where !supported.contains(String(match.1)) {
            if !found.contains(String(match.0)) { found.append(String(match.0)) }
        }
        if !found.isEmpty { unsupported.append("“\(name)” uses \(found.joined(separator: ", "))") }
    }

    /// The `commandPalette` properties that add the snippets and commands the merged `palette` doesn't have by name or title
    /// yet, with the names and titles added. An edit replaces a list whole, so it holds the main file's `own` entries too;
    /// those of packages, included files and profiles join it as the configuration loads.
    func adding(to palette: [String: ConfigurationValue], own: [String: ConfigurationValue]) throws
        -> (properties: [String: ConfigurationValue], added: [String]) {
        var names = Set(try palette["snippets"]?.decoded([PaletteSnippetConfiguration].self).map(\.name) ?? [])
        var titles = Set(try palette["commands"]?.decoded([PaletteCommandConfiguration].self).map(\.title) ?? [])
        let snippets = self.snippets.filter { names.insert($0.name).inserted }
        let commands = self.commands.filter { titles.insert($0.title).inserted }
        var properties: [String: ConfigurationValue] = [:]
        if !snippets.isEmpty {
            properties["snippets"] = .array(try (own["snippets"]?.decoded([ConfigurationValue].self) ?? []) + snippets.map(Self.object))
        }
        if !commands.isEmpty {
            properties["commands"] = .array(try (own["commands"]?.decoded([ConfigurationValue].self) ?? []) + commands.map(Self.object))
        }
        return (properties, snippets.map { "Snippet “\($0.name)”" } + commands.map { "Command “\($0.title)”" })
    }

    private static func object(_ snippet: PaletteSnippetConfiguration) -> ConfigurationValue {
        var object: [String: ConfigurationValue] = ["name": .string(snippet.name), "text": .string(snippet.text)]
        object["keyword"] = snippet.keyword.map(ConfigurationValue.string)
        return .object(object)
    }

    private static func object(_ command: PaletteCommandConfiguration) -> ConfigurationValue {
        var object: [String: ConfigurationValue] = ["title": .string(command.title)]
        object["url"] = command.url.map(ConfigurationValue.string)
        object["open"] = command.open.map(ConfigurationValue.string)
        return .object(object)
    }
}

extension PaletteImport {
    /// The snippets and commands as `commandPalette` properties, which the command line sends to the bar to add.
    var properties: [String: ConfigurationValue] {
        ["snippets": .array(snippets.map(Self.object)), "commands": .array(commands.map(Self.object))]
    }

    init(properties: [String: ConfigurationValue]) throws {
        snippets = try properties["snippets"]?.decoded([PaletteSnippetConfiguration].self) ?? []
        commands = try properties["commands"]?.decoded([PaletteCommandConfiguration].self) ?? []
    }
}
