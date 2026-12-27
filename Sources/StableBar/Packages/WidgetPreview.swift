import SwiftUI

/// A widget as the Store draws it, from its files and sample data: nothing runs.
struct WidgetSample {
    let widget: WidgetConfiguration
    /// What its bar and popup show; nil for a widget that shows no data, such as the Apple menu.
    let output: ScriptOutput?
    let popup: PopupConfiguration?
    /// Whether dashes stand in for values that only its scripts and providers report.
    let showsDashes: Bool

    /// `outputs` is a state of its package's sample. `popups` and `providers` are the ones the package defines, and `symbol`
    /// is the icon of a widget that sets none.
    @MainActor init(_ widget: WidgetConfiguration, symbol: String, popups: [String: PopupConfiguration] = [:],
                    providers: [String: ProviderConfiguration] = [:], outputs: [String: ScriptOutput] = [:]) {
        let providerType = widget.providerName.map { providers[$0]?.type ?? $0 }
        var sample: ScriptOutput?
        var isComplete = true
        switch widget.content {
        case .script:
            sample = outputs[widget.id]
            isComplete = sample != nil
        case let .provider(name) where providerType == DataSourceType.merge.name:
            let inputs = providers[name]!.providers.map { ($0, outputs[$0] ?? providerSample(type: providers[$0]!.type)) }
            let sampled = inputs.compactMap { name, sample in sample.map { (name: name, output: $0) } }
            sample = sampled.isEmpty ? nil : MergeSource.combined(sampled)
            isComplete = sampled.count == inputs.count
        case let .provider(name):
            sample = outputs[name] ?? providerSample(type: providerType!)
            isComplete = sample != nil
        default:
            break
        }
        var popup = widgetPopup(widget, popups: popups, chrome: WidgetChrome(sample), providerType: providerType)
        if sample == nil, !isComplete {
            // Bars and popups already draw a field without a value as a dash; a list needs rows to draw them in.
            let lists = popup?.layout.dataNeeds().lists ?? []
            sample = ScriptOutput(text: "—", icon: widget.icon ?? symbol, lists: Dictionary(uniqueKeysWithValues: lists.map { ($0, [[:], [:], [:]]) }))
            // A popup whose every part hides without its value would open empty.
            if popup?.layout.isBlank(fields: [:], values: [:]) == true { popup = nil }
        }
        self.widget = widget
        self.output = sample
        self.popup = popup
        showsDashes = !isComplete
    }

    /// A widget that shows only `symbol`.
    init(symbol: String) {
        widget = try! ConfigurationValue.object([
            "id": .string("symbol"), "type": .string("text"), "text": .string(""), "icon": .string(symbol),
            "position": .string(WidgetPosition.center.rawValue)
        ]).decoded(WidgetConfiguration.self)
        output = nil
        popup = nil
        showsDashes = false
    }
}

/// The sample a provider of `type` is drawn with: the docs images', else the one Settings draws its widget with.
@MainActor func providerSample(type: String) -> ScriptOutput? {
    DocsImages.sampleOutputs[type] ?? WidgetSampleContent.sample(provider: type)
}

/// The coding agents, what's kept for later, Quick toggles and sound mixer the Store's previews show, written as a scene
/// gives them. Built once; nothing reads or changes this Mac.
@MainActor enum StoreSamples {
    static let agents = AgentSessions(sample: try! JSONDecoder().decode([SceneFile.Agent].self, from: Data(#"""
        [
          { "project": "StableBar", "branch": "feat/store", "task": "Preview widgets in the Store", "minutes": 12, "subagents": 2 },
          {
            "project": "site", "branch": "main", "task": "Fix the pricing table on mobile", "minutes": 1,
            "asks": [{ "tool": "Bash", "input": { "command": "npm test -- pricing", "description": "Run the pricing tests" }, "always": ["Bash(npm test:*)"] }]
          },
          { "agent": "codex", "project": "docs", "branch": "main", "task": "Proofread the guide", "minutes": 25, "done": true,
            "reply": "Fixed 14 typos and two broken links in the widgets guide." }
        ]
        """#.utf8)).enumerated().map { SceneRenderer.agentSession($1, id: $0) }, configuration: AgentsConfiguration())

    static let later = SceneRenderer.later(SceneFile.Later(kept: [
        .init(text: "start a 45 minute timer for the bread", minutes: 27), .init(text: "remind me at 16:30 to call the garage", minutes: 40),
        .init(text: "I had an idea, a widget that waters the plants", minutes: 200),
    ]))

    static let toggles = SceneRenderer.quickToggles(try! JSONDecoder().decode(SceneFile.QuickToggles.self, from: Data(#"""
        {
          "states": { "bluetooth": true, "darkMode": true, "nightShift": false, "trueTone": true, "desktopIcons": false, "dockAutohide": true },
          "brightness": 0.68, "keepAwakeMinutes": 42, "disks": ["Backup"], "network": { "interface": "en0", "address": "192.168.1.42" }
        }
        """#.utf8)))

    static let mixer: AudioMixer = {
        let sample = try! JSONDecoder().decode(SceneFile.Mixer.self, from: Data(#"""
            {
              "apps": [
                { "id": "com.apple.Music", "name": "Music", "volume": 1, "boost": 1.5, "playing": true },
                { "id": "com.apple.Safari", "name": "Safari", "muted": true },
                { "id": "com.apple.podcasts", "name": "Podcasts", "output": "airpods", "normalize": true }
              ],
              "outputs": [{ "uid": "speakers", "name": "MacBook Pro Speakers" }, { "uid": "airpods", "name": "AirPods Pro" }]
            }
            """#.utf8))
        return AudioMixer(sample: sample.state)
    }()
}

extension WidgetAddChoice {
    /// The widget this included choice adds, in the middle of the bar. Its warning style is left out: it names theme
    /// tokens that only a loaded configuration resolves, and a sample never shows a warning.
    var sampleWidget: WidgetConfiguration { Self.sampleWidgets[id]! }

    private static let sampleWidgets = Dictionary(uniqueKeysWithValues: WidgetAddCatalog.builtIns.map { choice in
        (choice.id, try! ConfigurationValue.object(choice.properties!.filter { $0.key != "style" }.merging([
            "id": .string(choice.id), "position": .string(WidgetPosition.center.rawValue)
        ]) { $1 }).decoded(WidgetConfiguration.self))
    })
}
