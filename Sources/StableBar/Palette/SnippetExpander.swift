import AppKit
import Carbon.HIToolbox

/// Pastes a snippet in place of its keyword as it's typed in any app, while `commandPalette.expandSnippets` is on. It
/// watches keys and clicks in other apps, which needs Accessibility access, and has `SnippetExpansionStateMachine`
/// spot the keywords.
@MainActor
final class SnippetExpander {
    static let shared = SnippetExpander()

    /// The snippets it expands, by keyword.
    private var snippets: [String: PaletteSnippetConfiguration] = [:]
    private var machine = SnippetExpansionStateMachine(keywords: [])
    private var monitor: Any?
    private var activation: NSObjectProtocol?

    func configure(_ configuration: CommandPaletteConfiguration) {
        let expands = configuration.enabled && configuration.expandSnippets
        let snippets = expands ? Dictionary(configuration.snippets.compactMap { snippet in snippet.keyword.map { ($0, snippet) } },
                                            uniquingKeysWith: { first, _ in first }) : [:]
        guard snippets != self.snippets else { return }
        self.snippets = snippets
        machine = SnippetExpansionStateMachine(keywords: Set(snippets.keys))
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        monitor = nil
        activation = nil
        guard !snippets.isEmpty else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { event in
            let change = event.type == .keyDown
                ? SnippetExpansionStateMachine.event(keyCode: Int(event.keyCode), flags: UInt(event.modifierFlags.rawValue),
                                                     characters: event.characters ?? "")
                : .interrupted
            MainActor.assumeIsolated { SnippetExpander.shared.handle(change) }
        }
        activation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                                       object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { SnippetExpander.shared.handle(.interrupted) }
        }
    }

    private func handle(_ event: SnippetExpansionStateMachine.Event) {
        // Keys typed while secure input is on never reach the monitor, so the typing starts over.
        for effect in machine.handle(IsSecureEventInputEnabled() ? .interrupted : event) {
            switch effect {
            case let .expand(keyword):
                PaletteSnippets.press(CGKeyCode(kVK_Delete), times: keyword.count)
                PaletteSnippets.paste(snippets[keyword]!)
            }
        }
    }
}
