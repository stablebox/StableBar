import SwiftUI

/// A widget drawn with sample data, its blocks inheriting `inheritedStyle` and styled by `roles` as on the bar.
struct WidgetSampleContent: View {
    let widget: WidgetConfiguration
    let inheritedStyle: WidgetStyle
    var roles: [String: WidgetStyle] = [:]
    var date = Self.sampleDate

    static let sampleDate = Date(timeIntervalSince1970: 1_792_573_260)
    /// The history a sample graph draws.
    static let samples = (0..<60).map { [0.2, 0.35, 0.24, 0.5, 0.38, 0.24][$0 % 6] }

    var body: some View {
        Group {
            switch widget.content {
            case .workspaces:
                HStack(spacing: 12) { Text("1").foregroundStyle(Color.accentColor); Text("2"); Text("3") }
            case .appleMenu: Image(systemName: "apple.logo")
            case .stableBar: if let image = NSImage(named: "StatusBarIconTemplate") { Image(nsImage: image) }
            case let .appMenu(expandOnHover, _): Text(expandOnHover ? "Finder" : "File   Edit   View")
            case .spacer: Label("Space", systemImage: "arrow.left.and.right")
            case .agents: Label("Agents", systemImage: "sparkles")
            case .later: Label("Later", systemImage: "bookmark")
            case .dropShelf: Image(systemName: "tray")
            case .quickToggles: Image(systemName: widget.icon ?? widget.content.symbol)
            case let .dockedApp(apps):
                if let layout = widget.layout {
                    ownLayout(layout)
                } else {
                    HStack(spacing: 6) {
                        if apps.isEmpty { Image(systemName: "menubar.dock.rectangle") }
                        ForEach(apps, id: \.app) { Image(nsImage: DockedApps.icon($0)).resizable().frame(width: 16, height: 16) }
                    }
                }
            case .contextualHUD:
                if let layout = widget.layout {
                    ownLayout(layout)
                } else {
                    // The call strip's buttons, as the HUD shows them for a call app.
                    HStack(spacing: 8) { ForEach(["mic.fill", "person.crop.rectangle", "gobackward.15"], id: \.self) { Image(systemName: $0) } }
                }
            default:
                let sample = Self.sample(provider: widget.providerName)
                let output = sample ?? ScriptOutput(text: "Sample", icon: widget.icon ?? "terminal")
                let label = widget.label(output: output, activeApp: "Finder", date: date)
                // A built-in provider's sample has the fields its widgets' own layouts read.
                let layout = (sample == nil ? nil : widget.layout) ?? widget.defaultLayout(label, output: output, appIcon: false)!
                PopupBlockView(block: layout, inheritedStyle: inheritedStyle, fields: label.fields,
                               context: BlockContext(samples: Self.samples, values: output.values ?? [:], series: output.series ?? [:],
                                                     roles: roles, fillsWidth: false,
                                                     open: { _ in }, runAction: { _, _ in }))
            }
        }
    }

    /// A layout of its own, which replaces a docked app station or the HUD on the bar. A package's layout shows before
    /// the package is installed, so it loads no image from the network.
    private func ownLayout(_ layout: PopupBlock) -> some View {
        PopupBlockView(block: layout, inheritedStyle: inheritedStyle, fields: [:],
                       context: BlockContext(roles: roles, fillsWidth: false, open: { _ in }, runAction: { _, _ in }))
            .environment(\.offline, true)
    }

    /// The sample Settings draws a widget of a built-in `provider` with.
    static func sample(provider: String?) -> ScriptOutput? {
        switch provider {
        case "battery": ScriptOutput(text: "82%", icon: "battery.75percent", value: 0.82, fields: ["state": "battery", "percent": "82"], values: ["percent": 0.82])
        case "audio": ScriptOutput(text: "45%", icon: "speaker.wave.2", value: 0.45)
        case "inputSource": ScriptOutput(text: "FR", icon: "keyboard")
        case "privacy": ScriptOutput(text: "", fields: ["microphone": "true"])
        case "system": ScriptOutput(text: "24%", icon: "cpu", value: 0.24, fields: ["cpu": "24", "memory": "54", "disk": "62"], values: ["cpu": 0.24, "memory": 0.54, "disk": 0.62])
        case "network": ScriptOutput(text: "↓1.2 MiB/s ↑240 KiB/s", icon: "network",
                                       fields: ["downloadRate": "1.2 MiB/s", "uploadRate": "240 KiB/s",
                                                "downloadValue": "1.2", "downloadUnit": "M",
                                                "uploadValue": "240", "uploadUnit": "K",
                                                "connection": "wifi", "connectionIcon": "wifi"],
                                       series: ["downloadActivity": Self.samples,
                                                "uploadActivity": Self.samples.map { $0 * 0.45 }])
        case "calendar": ScriptOutput(text: "Team meeting", icon: "calendar", fields: ["title": "Team meeting", "phase": "soon", "minutes": "9", "countdown": "in 9m",
                                                                                                 "joinCommand": "open 'https://meet.google.com'"])
        default: nil
        }
    }
}
