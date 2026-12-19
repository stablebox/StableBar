import SwiftUI

/// A widget as the Store draws it, from its files and sample data: nothing runs.
struct WidgetSample {
    let widget: WidgetConfiguration
    /// What its bar and popup show; nil for a widget that shows no data, such as the Apple menu.
    let output: ScriptOutput?
    /// Its popup, when sample data fills it in.
    let popup: PopupConfiguration?
    /// Whether it opens a popup that only live data fills in.
    let popupNeedsLiveData: Bool

    /// Nil when what `widget` shows on the bar comes from a script or from a provider without sample data. `popups` and
    /// `providers` are the ones its package defines.
    @MainActor init?(_ widget: WidgetConfiguration, popups: [String: PopupConfiguration] = [:],
                     providers: [String: ProviderConfiguration] = [:]) {
        let providerType = widget.providerName.map { providers[$0]?.type ?? $0 }
        var coversPopup = true
        switch widget.content {
        case .script:
            return nil
        case let .provider(name) where providerType == DataSourceType.merge.name:
            let inputs = providers[name]!.providers.map { ($0, providerSample(type: providers[$0]!.type)) }
            let sampled = inputs.compactMap { name, sample in sample.map { (name: name, output: $0) } }
            guard !sampled.isEmpty else { return nil }
            output = MergeSource.combined(sampled)
            coversPopup = sampled.count == inputs.count
        case .provider:
            guard let sample = providerSample(type: providerType!) else { return nil }
            output = sample
        default:
            output = nil
        }
        let popup = widgetPopup(widget, popups: popups, chrome: nil, providerType: providerType)
        self.widget = widget
        self.popup = coversPopup && popup?.showsLiveState == false ? popup : nil
        popupNeedsLiveData = popup != nil && self.popup == nil
    }

    /// A widget that shows only `symbol`.
    init(symbol: String) {
        widget = try! ConfigurationValue.object([
            "id": .string("symbol"), "type": .string("text"), "text": .string(""), "icon": .string(symbol),
            "position": .string(WidgetPosition.center.rawValue)
        ]).decoded(WidgetConfiguration.self)
        output = nil
        popup = nil
        popupNeedsLiveData = false
    }

    /// What the Store says under it.
    var caption: String? {
        if popupNeedsLiveData { return "Its popup shows live data once you add it." }
        return output != nil || popup != nil ? "Shown with sample data." : nil
    }
}

/// The sample a provider of `type` is drawn with: the docs images', else the one Settings draws its widget with.
@MainActor private func providerSample(type: String) -> ScriptOutput? {
    DocsImages.sampleOutputs[type] ?? WidgetSampleContent.sample(provider: type)
}

/// A package's widgets on a strip of the bar in `look`, the chosen one with its popup under it, for the package's page.
/// When none of them can be drawn, the author's screenshot stands in.
struct WidgetPreview: View {
    let widgets: [WidgetConfiguration]
    var popups: [String: PopupConfiguration] = [:]
    var providers: [String: ProviderConfiguration] = [:]
    var screenshot: Data?
    let look: Configuration
    @State private var shownID: String?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let samples = widgets.compactMap { WidgetSample($0, popups: popups, providers: providers) }
        VStack(alignment: .leading, spacing: 8) {
            if let sample = samples.first(where: { $0.widget.id == shownID }) ?? samples.first {
                if samples.count > 1 {
                    Picker("Widget", selection: Binding(get: { sample.widget.id }, set: { shownID = $0 })) {
                        ForEach(samples, id: \.widget.id) { Text($0.widget.id).tag($0.widget.id) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                // A popup wider than the page is cut at its sides rather than widening the page.
                WidgetStage(sample: sample, look: look)
                    .padding(.bottom, 28)
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .background(SampleWallpaper())
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .environment(\.colorScheme, look.bar.appearance?.colorScheme ?? colorScheme)
                if let caption = sample.caption {
                    Text(caption).font(.caption).foregroundStyle(.secondary)
                }
            } else if let screenshot, let image = NSImage(data: screenshot) {
                Image(nsImage: image).resizable().scaledToFit().padding(8)
                    .frame(maxWidth: .infinity, maxHeight: 150)
                    .background(SettingsPalette.field, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)
                Text("The author’s screenshot. On your bar it takes your look, and its popup shows live data.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// A Store item's picture, filling the frame it's given: its widget alone, larger on a card, or a theme's sample bar. A
/// package whose widgets sample data can't draw shows its symbol on the bar, as a widget that shows only an icon.
struct StoreItemPreview: View, Equatable {
    let id: String
    /// Nil while it loads.
    let data: PackagePreviewData?
    var failed = false
    let symbol: String
    let look: Configuration?
    /// The configuration `look` comes from. Previews are compared by it instead of by `look`, so hovering or selecting
    /// redraws the card around them, not the preview.
    let document: [String: ConfigurationValue]
    let card: Bool
    @Environment(\.colorScheme) private var colorScheme

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && (lhs.data == nil) == (rhs.data == nil) && lhs.failed == rhs.failed && lhs.card == rhs.card
            && lhs.document == rhs.document
    }

    var body: some View {
        let sample = data.map { data in
            data.widgets.lazy.compactMap { WidgetSample($0, popups: data.popups, providers: data.providers) }.first ?? WidgetSample(symbol: symbol)
        }
        GeometryReader { proxy in
            Group {
                if let theme = data?.theme {
                    PackagePreview(look: theme.configuration(for: colorScheme == .dark ? .dark : .light))
                        .frame(width: proxy.size.width / 0.5625, height: proxy.size.height / 0.5625)
                        .scaleEffect(0.5625, anchor: .topLeading)
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                } else if let sample, let look {
                    let scale = card ? 1.1 : 0.45
                    WidgetStage(sample: sample, look: look, showsPopup: false)
                        .frame(width: proxy.size.width / scale, height: proxy.size.height / scale)
                        .scaleEffect(scale, anchor: .topLeading)
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                        .background(SampleWallpaper())
                        .environment(\.colorScheme, look.bar.appearance?.colorScheme ?? colorScheme)
                } else if data != nil || failed {
                    Image(systemName: symbol).font(.system(size: card ? 28 : 14)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(SettingsPalette.field)
        .clipShape(RoundedRectangle(cornerRadius: card ? 7 : 6))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// `sample`'s widget alone in the middle of a strip of the bar in `look`, with its popup under it when `showsPopup`.
private struct WidgetStage: View {
    let sample: WidgetSample
    let look: Configuration
    var showsPopup = true

    var body: some View {
        var centered = sample.widget
        centered.position = .center
        return VStack(spacing: 0) {
            ThemeSampleBar(look: look, widgets: [centered])
            if showsPopup, let popup = sample.popup {
                PopupSample(popup: popup, widget: sample.widget, output: sample.output, look: look)
                    .padding(.top, popup.gap(below: look.bar) - look.bar.verticalMargin)
            }
        }
        .environment(\.widgetSample, sample.output)
        .environment(\.fixedDate, WidgetSampleContent.sampleDate)
        .environment(\.offline, true)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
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

extension PopupConfiguration {
    /// Whether the popup shows the Mac's live state, such as the agents' sessions or the apps playing sound, which a
    /// preview can't draw from sample data.
    var showsLiveState: Bool {
        switch layout.content {
        case .agentSessions, .quickToggles, .essentials(.audio, _, _): true
        default: false
        }
    }
}

/// `popup` in `look`, as `widget` opens it from the bar, drawn with `output`.
private struct PopupSample: View {
    let popup: PopupConfiguration
    let widget: WidgetConfiguration
    let output: ScriptOutput?
    let look: Configuration

    var body: some View {
        let style = popup.baseStyle(widget: widget, defaults: look.popupDefaults.popupStyle(over: look.defaults))
        let resolved = style.resolved(for: StyleStates())
        let appearance = WidgetAppearance(resolved, defaults: WidgetStyle(spacing: PopupConfiguration.blockSpacing))
        PopupBlockView(block: popup.layout, inheritedStyle: style, fields: output?.fields ?? [:],
                       context: BlockContext(lists: output?.lists ?? [:], samples: WidgetSampleContent.samples, menu: widget.menu ?? [],
                                             values: output?.values ?? [:], roles: look.roles, open: { _ in }, runAction: { _, _ in }),
                       topLevel: true)
            .padding(.horizontal, appearance.paddingHorizontal)
            .padding(.vertical, appearance.paddingVertical)
            .frame(width: CGFloat(popup.style.width ?? 360), alignment: .leading)
            .modifier(PopupBackground(style: resolved, glass: look.bar.glass, backgrounds: PopupBackgrounds()))
            .tint(appearance.accent)
            .shadow(color: .black.opacity(0.28), radius: 18, y: 8)
    }
}
