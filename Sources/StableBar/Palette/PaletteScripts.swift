import AppKit

/// The person's own commands, from `commandPalette.commands` and packages: a shell command, an address, or a file, folder
/// or app to open. One with `{query}` asks for it first; `{selection}` is the text selected in the app in front.
@MainActor
enum PaletteScripts {
    /// `commands`, with the web search for any search while none of them is a fallback.
    static func entries(_ commands: [PaletteCommandConfiguration], webSearch: CommandPaletteConfiguration.WebSearch,
                        environment: [String: String]) -> [PaletteEntry] {
        var commands = commands
        if !commands.contains(where: \.fallback), let (name, url) = webSearch.engine {
            var search = PaletteCommandConfiguration(title: "Search \(name)", url: url)
            search.fallback = true
            commands.append(search)
        }
        return commands.map { configured in
            let target = configured.command ?? configured.url ?? configured.open!
            let path = configured.open.map { ($0 as NSString).expandingTildeInPath }
            var command = PaletteCommand(id: configured.id, title: configured.title, kind: .script, subtitle: target,
                                         symbol: configured.symbol ?? (configured.url == nil ? nil : "link"), keywords: configured.keywords,
                                         appIcon: configured.symbol == nil ? path : nil)
            if target.contains("{query}") {
                command.argument = "Query"
                command.listedBeforeTyping = .whenRecent
            }
            command.isFallback = configured.fallback
            return PaletteEntry(command: command, runWithInput: { run(configured, query: $0, environment: environment) }) {
                run(configured, query: "", environment: environment)
            }
        }
    }

    private static func run(_ configured: PaletteCommandConfiguration, query: String, environment: [String: String]) {
        Task {
            let target = configured.command ?? configured.url ?? configured.open!
            let selection = target.contains("{selection}") ? await selectedText() : ""
            if let command = configured.command {
                // What's typed and selected reach the shell as variables, so no quote in them can end the command early.
                let script = command.replacingOccurrences(of: "{query}", with: "\"$QUERY\"")
                    .replacingOccurrences(of: "{selection}", with: "\"$SELECTION\"")
                do {
                    let output = try await runCommand("/bin/zsh", arguments: ["-c", script], timeout: 300,
                                                      environment: environment.merging(["QUERY": query, "SELECTION": selection]) { $1 })
                    let text = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { FeedbackToast.shared.show(configured.title, detail: text, symbol: "terminal", tone: .neutral) }
                } catch {
                    PaletteSystemCommands.warn("\(configured.title) failed", errorMessage(error))
                }
                return
            }
            let address = configured.url.map { url in
                URL(string: url.replacingOccurrences(of: "{query}", with: encoded(query))
                    .replacingOccurrences(of: "{selection}", with: encoded(selection)))
            } ?? URL(fileURLWithPath: (configured.open!.replacingOccurrences(of: "{query}", with: query)
                .replacingOccurrences(of: "{selection}", with: selection) as NSString).expandingTildeInPath)
            if let address, NSWorkspace.shared.open(address) { return }
            PaletteSystemCommands.warn("Couldn’t open \(configured.title)", target)
        }
    }

    /// `text` as a value in an address's query, where `&`, `+`, `=` and `#` would otherwise end it or change it.
    private static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=#?"))) ?? ""
    }

    /// The text selected in the app in front, read through Accessibility, or nothing.
    private static func selectedText() async -> String {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return "" }
        return (try? await BlockingWork.run {
            var focused: CFTypeRef?
            var selected: CFTypeRef?
            guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute as CFString, &focused) == .success,
                  AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXSelectedTextAttribute as CFString, &selected) == .success
            else { return "" }
            return selected as? String ?? ""
        }) ?? ""
    }
}
