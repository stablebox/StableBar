import SwiftUI

/// What Labs › Describe a widget shows besides the list of widgets.
enum DescribedPage: Equatable {
    /// The one being written.
    case new
    case widget(String)
}

/// Labs › Describe a widget: a widget asked for in plain words, and the ones built that way.
struct DescribeWidgetView: View {
    let editor: ConfigurationEditor
    @State private var deleting: WidgetPackageManifest?
    @FocusState private var focused: Bool
    @Environment(\.offscreenSnapshot) private var offscreen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var library: PackageLibrary { editor.store.packageLibrary }
    private var described: DescribedWidgets { library.described }
    private var text: String { described.description.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The versions of the widget whose page shows, none for one that's being written, or nil for the list.
    private var shownVersions: [DescribedWidgets.Version]? {
        switch editor.describedPage {
        case .new: []
        case let .widget(id): described.widgets[id]
        case nil: nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let shownVersions { DescribedWidgetPage(editor: editor, versions: shownVersions) } else { list }
        }
        .animation(.easeOut(duration: 0.12), value: editor.describedPage == nil)
        .task { await described.load() }
        .onAppear(perform: checkWriters)
        .onReceive(NotificationCenter.default.publisher(for: loginShellEnvironmentLoaded)) { _ in checkWriters() }
        // Such as after signing in to one in Terminal.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in checkWriters() }
        .onChange(of: editor.store.effectiveDocument) { library.configurationChanged() }
        // Also when it's finished before the page shows again.
        .onChange(of: described.machine.mode, initial: true) { _, mode in
            guard editor.describedPage == .new else { return }
            switch mode {
            case let .written(_, version): editor.describedPage = .widget(version.id)
            case .writing, .answered: break
            // The list says what went wrong, with the words still in its field.
            case .idle, .failed: editor.describedPage = nil
            }
        }
    }

    private func checkWriters() {
        if !offscreen { described.choice.checkWriters() }
    }

    private var list: some View {
        VStack(spacing: 0) {
            SettingsPageHeader(LabsFeature.describeWidget.title, parent: (CustomizationSection.labs.rawValue, { editor.labsFeature = nil }))
            Divider()
            SettingsScrollView { _ in
                VStack(alignment: .leading, spacing: 0) {
                    SettingsGroup("What should it show?") { request }
                    if described.machine.request == nil { SettingsGroup("Ideas for this Mac") { ideas } }
                    SettingsGroup("Your widgets") {
                        if described.widgets.isEmpty {
                            Text("What you build is kept here, on your bar or off it, until you delete it.")
                                .foregroundStyle(.secondary).groupRow()
                        }
                        ForEach(described.widgets.values.sorted { $0.last!.manifest.name.localizedStandardCompare($1.last!.manifest.name) == .orderedAscending },
                                id: \.[0].manifest.id) { DescribedWidgetRow(versions: $0, editor: editor, deleting: $deleting) }
                        if let error = described.error ?? library.error { StoreErrorLabel(error).groupRow() }
                    }
                }
                .font(.system(size: 13))
                .padding(.bottom, 28)
                .animation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.25), value: described.widgets.keys.sorted())
            }
        }
        .confirmsDeleting($deleting, in: library) {}
    }

    private var request: some View {
        @Bindable var described = described
        let isWriting = described.machine.request != nil
        return VStack(alignment: .leading, spacing: 10) {
            TextField("What should it show?", text: $described.description,
                      prompt: Text("The next train from Zürich HB to Bern, and the next five when I click it"), axis: .vertical)
                .labelsHidden()
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .lineLimit(2...6)
                .focused($focused)
                .onSubmit(build)
                .disabled(isWriting)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(SettingsPalette.field, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).pixelBorder(focused ? Color.accentColor : SettingsPalette.groupBorder,
                                                                       width: focused ? 2 : 1))
            if let request = described.machine.request {
                WidgetProgressRow(described: described) { editor.describedPage = request.changing.map { .widget($0.id) } ?? .new }
            } else {
                let writer = described.choice.writer
                HStack(spacing: 8) {
                    WidgetWriterButton(choice: described.choice)
                    Spacer(minLength: 8)
                    Button(writer == .chat ? "Copy request" : "Build widget", action: build)
                        .buttonStyle(.borderedProminent)
                        .disabled(text.isEmpty || described.choice.isSignedOut)
                }
                Text(described.choice.isSignedOut ? "\(writer.name) isn’t signed in. Choose it above to sign in." : writer.note)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if case let .failed(request, error) = described.machine.mode, request.changing == nil { StoreErrorLabel(error) }
            if case let .answered(request, reply) = described.machine.mode {
                Divider()
                WidgetReply(request: request, reply: reply, described: described)
                Button("Answer") { editor.describedPage = request.changing.map { .widget($0.id) } ?? .new }.controlSize(.small).padding(.leading, 24)
            }
        }
        .groupRow()
    }

    private var ideas: some View {
        ForEach(WidgetIdea.all, id: \.symbol) { idea in
            Button {
                described.description = idea.text
                focused = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: idea.symbol).foregroundStyle(.secondary).frame(width: 18)
                    Text(idea.text).frame(maxWidth: .infinity, alignment: .leading)
                }
                .groupRow()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Fills in the description")
        }
    }

    private func build() {
        guard !text.isEmpty, !described.choice.isSignedOut, described.machine.request == nil else { return }
        // Answers are given on the page.
        described.send(.cancel)
        described.ask(text)
        editor.describedPage = .new
    }
}

/// A description to start from.
private struct WidgetIdea {
    let symbol: String
    let text: String

    static let all: [WidgetIdea] = {
        // `America/Argentina/Buenos_Aires` names its city last, and `GMT` names none.
        let zone = TimeZone.current.identifier.split(separator: "/")
        let city = zone.count > 1 ? zone.last!.replacing("_", with: " ") : "London"
        return [
            WidgetIdea(symbol: "thermometer.medium", text: "The temperature in \(city), and today’s high, low and chance of rain when I click it"),
            WidgetIdea(symbol: "arrow.down.circle", text: "How much space my Downloads folder takes, and its five biggest files when I click it"),
            WidgetIdea(symbol: "calendar", text: "How long until my next meeting, and the rest of today’s when I click it")
        ]
    }()
}

private struct DescribedWidgetRow: View {
    let versions: [DescribedWidgets.Version]
    let editor: ConfigurationEditor
    @Binding var deleting: WidgetPackageManifest?
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var library: PackageLibrary { editor.store.packageLibrary }

    var body: some View {
        let active = versions.first { library.isActive($0.manifest) }?.manifest
        // One that was on the bar comes back as it was there.
        let kept = versions.first { version in library.selections.contains { $0.id == version.manifest.id && $0.version == version.manifest.version } }
        let manifest = active ?? kept?.manifest ?? versions.last!.manifest
        let ready = library.described.ready(manifest.id)
        HStack(spacing: 12) {
            Button { editor.describedPage = .widget(manifest.id) } label: {
                HStack(spacing: 12) {
                    DescribedWidgetTile(manifest: manifest, editor: editor).opacity(active == nil ? 0.55 : 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(manifest.name).fontWeight(.medium).lineLimit(1)
                        if let ready {
                            Label(ready.number == 1 ? "Ready" : "Version \(ready.number) is ready", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 11.5, weight: .medium)).foregroundStyle(.tint)
                        } else {
                            DescribedWidgetStatus(isOnBar: active != nil, error: editor.store.widgetScripts.scripts[manifest.id]?.error)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows its changes and what it runs")
            if ready != nil {
                Button("See it") { editor.describedPage = .widget(manifest.id) }.buttonStyle(.borderedProminent)
            } else if let active {
                Button("Remove from bar") { library.removeDescribed(active) }
            } else if kept != nil {
                Button("Add to bar") { add(manifest) }
            } else {
                // Its page shows what it runs before it's first added.
                Button("Add to bar…") { editor.describedPage = .widget(manifest.id) }
            }
            Button { deleting = manifest } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help("Delete…")
                .accessibilityLabel("Delete \(manifest.name)")
        }
        .groupRow()
        .background(hovering ? SettingsPalette.control : .clear)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.25), value: active?.version)
    }

    private func add(_ manifest: WidgetPackageManifest) {
        Task {
            await library.selectInstalled(manifest)
            // Another package shows still when this one couldn't be read.
            guard let draft = library.draft, draft.inspection.manifest.versionKey == manifest.versionKey else { return }
            await library.add(draft)
            // Its page says what went wrong.
            if draft.error != nil || draft.credentialsError != nil { editor.describedPage = .widget(manifest.id) }
        }
    }
}

struct DescribedWidgetStatus: View {
    let isOnBar: Bool
    let error: String?

    var body: some View {
        if isOnBar, let error {
            Text("Stopped").font(.system(size: 11.5)).foregroundStyle(SettingsPalette.warning).help(error)
        } else if isOnBar {
            StatusLabel(status: .onBar)
        } else {
            Label("Kept for later", systemImage: "clock").font(.system(size: 11.5)).foregroundStyle(.secondary)
        }
    }
}

/// A widget as it looks on the bar, from its sample.
private struct DescribedWidgetTile: View {
    private static let plate = CGSize(width: 116, height: 40)

    let manifest: WidgetPackageManifest
    let editor: ConfigurationEditor
    @State private var size = CGSize(width: 1, height: 1)
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let library = editor.store.packageLibrary
        ZStack {
            if let data = library.previews[manifest.versionKey], let look = editor.store.configuration {
                StoreWidgetScene(data: data, symbol: "text.bubble", state: 0, look: look, scheme: colorScheme).tile
                    .fixedSize()
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
                    .scaleEffect(min(1, (Self.plate.width - 16) / size.width))
                    .allowsHitTesting(false)
            }
        }
        .frame(width: Self.plate.width, height: Self.plate.height)
        .background(SettingsPalette.stage, in: RoundedRectangle(cornerRadius: 8))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
        .task(id: manifest.versionKey) { await library.loadPreview(manifest) }
    }
}

extension View {
    /// Asks before `widget` is deleted for good.
    func confirmsDeleting(_ widget: Binding<WidgetPackageManifest?>, in library: PackageLibrary, onDeleted: @escaping () -> Void) -> some View {
        confirmationDialog(widget.wrappedValue.map { "Delete “\($0.name)” forever?" } ?? "",
                           isPresented: Binding(get: { widget.wrappedValue != nil }, set: { if !$0 { widget.wrappedValue = nil } }),
                           presenting: widget.wrappedValue) { manifest in
            Button("Delete forever", role: .destructive) {
                Task {
                    await library.described.delete(manifest.id)
                    onDeleted()
                }
            }
        } message: { _ in
            Text("Its files, every version, its settings and any saved password are deleted, and it comes off your bar. This can’t be undone.")
        }
    }
}
