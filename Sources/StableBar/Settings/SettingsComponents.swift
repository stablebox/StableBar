import AppKit
import SwiftUI

enum SettingsPalette {
    static let background = dynamic(light: 0xf5f5f7ff, dark: 0x1e1e20ff)
    static let sidebar = dynamic(light: 0xebebeeff, dark: 0x252527ff)
    static let stage = dynamic(light: 0xe6e6eaff, dark: 0x161618ff)
    /// The frame around the bar stage's screen, where its pill handles hang.
    static let bezel = dynamic(light: 0xd6d6dcff, dark: 0x0c0c0eff)
    static let group = dynamic(light: 0xffffffff, dark: 0x2a2a2dff)
    static let groupBorder = dynamic(light: 0x00000014, dark: 0xffffff12)
    static let separator = dynamic(light: 0x00000013, dark: 0xffffff13)
    static let control = dynamic(light: 0x0000000e, dark: 0xffffff14)
    static let controlHover = dynamic(light: 0x00000017, dark: 0xffffff21)
    static let field = dynamic(light: 0xffffffff, dark: 0x00000047)
    static let selectedSegment = dynamic(light: 0xffffffff, dark: 0x5b5b60ff)
    static let profile = dynamic(light: 0xa742d8ff, dark: 0xbf5af2ff)
    static let profileSoft = dynamic(light: 0xa742d81c, dark: 0xbf5af22b)
    static let success = dynamic(light: 0x1f9d48ff, dark: 0x30d158ff)
    static let warning = dynamic(light: 0xc77700ff, dark: 0xff9f0aff)

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            NSColor(HexColor(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light).color)
        })
    }
}

extension EnvironmentValues {
    @Entry var showsValueSources = false
    /// The settings group Settings search just scrolled to, which flashes.
    @Entry var searchHighlight: String?
    @Entry var searchHighlighted = false
}

extension View {
    /// Makes a settings group where Settings search scrolls for `id`, and flashes it once search has.
    func searchTarget(_ id: String) -> some View {
        modifier(SearchTarget(id: id))
    }
}

private struct SearchTarget: ViewModifier {
    let id: String
    @Environment(\.searchHighlight) private var highlight

    func body(content: Content) -> some View {
        content
            .environment(\.searchHighlighted, highlight == id)
            .id(id)
    }
}

struct Scrub {
    let value: Binding<Double>
    let range: ClosedRange<Double>
    var step: Double = 1
    var smallest: Double?
}

extension ClosedRange<Double> {
    /// `value`, or when it lands strictly between the lower bound and `smallest`, whichever of the two it moved toward
    /// from `start`.
    func stepped(_ value: Double, from start: Double, smallest: Double?) -> Double {
        guard let smallest, value != start, value > lowerBound, value < smallest else { return value }
        return value > start ? smallest : lowerBound
    }
}

private struct ScrubModifier: ViewModifier {
    let scrub: Scrub
    @State private var start: Double?

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { drag in
                    let origin = start ?? scrub.value.wrappedValue
                    start = origin
                    let steps = (drag.translation.width / 3).rounded() * (NSEvent.modifierFlags.contains(.shift) ? 10 : 1)
                    let moved = min(max(origin + steps * scrub.step, scrub.range.lowerBound), scrub.range.upperBound)
                    let value = scrub.range.stepped(moved, from: origin, smallest: scrub.smallest)
                    if value != scrub.value.wrappedValue { scrub.value.wrappedValue = value }
                }
                .onEnded { _ in start = nil })
    }
}

extension View {
    func scrubbing(_ scrub: Scrub?) -> some View {
        Group {
            if let scrub { modifier(ScrubModifier(scrub: scrub)) } else { self }
        }
    }
}

struct SettingRow<Control: View>: View {
    let title: String
    var property: PropertySources?
    var source: String?
    var reset: (() -> Void)?
    var scrub: Scrub?
    var hint: String?
    @ViewBuilder let control: Control
    @State private var explaining = false
    @Environment(\.showsValueSources) private var showsSources

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                RevertSettingButton(title: title, property: property, reset: reset)
                control
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).scrubbing(scrub)
                if let hint { Text(hint).font(.caption).foregroundStyle(.secondary) }
                if showsSources, let source {
                    Button { explaining = true } label: {
                        Text(source).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .disabled(property == nil)
                    .help("Show where this value comes from")
                }
            }
        }
        .popover(isPresented: $explaining, arrowEdge: .bottom) {
            if let property { SourcePopover(title: title, property: property, reset: reset) }
        }
    }
}

struct RevertSettingButton: View {
    let title: String
    let property: PropertySources?
    let reset: (() -> Void)?
    @State private var explaining = false
    @Environment(\.showsValueSources) private var showsSources

    var body: some View {
        ZStack {
            if let reset {
                Button(action: reset) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(.secondary)
                .help("Revert \(title.lowercased()) to its inherited value")
                .accessibilityLabel("Revert \(title)")
            } else if showsSources, property != nil {
                Button { explaining = true } label: {
                    Image(systemName: "info.circle")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(.secondary)
                .help("Show where \(title.lowercased()) comes from")
                .accessibilityLabel("Sources for \(title)")
            }
        }
        .frame(width: 24, height: 24)
        .buttonStyle(.plain)
        .contextMenu {
            if property != nil {
                Button("Show value sources") { explaining = true }
            }
        }
        .popover(isPresented: $explaining, arrowEdge: .bottom) {
            if let property { SourcePopover(title: title, property: property, reset: reset) }
        }
    }
}

struct SourcePopover: View {
    @Environment(BarStore.self) private var store
    let title: String
    let property: PropertySources
    let reset: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(property.sources.reversed().enumerated()), id: \.offset) { index, source in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(Color.accentColor)
                            .opacity(index == 0 ? 1 : 0)
                        Text(source.origin.map(store.sourceText) ?? source.title)
                            .fontWeight(index == 0 ? .semibold : .regular)
                            .foregroundStyle(index == 0 ? .primary : .secondary)
                        Spacer(minLength: 12)
                        Text((source.resolvedValue ?? source.value).sourceDescription)
                            .foregroundStyle(index == 0 ? .primary : .secondary)
                            .lineLimit(1)
                            .textSelection(.enabled)
                    }
                    .font(.callout)
                }
            }
            if property.isMasked {
                Text("Your saved value is overridden by the source above it.").font(.caption).foregroundStyle(SettingsPalette.warning)
            }
            Text("The top value wins. The others are what you’d get without it.").font(.caption).foregroundStyle(.secondary)
            HStack {
                if let profile = property.sources.last?.origin?.profile, let open = store.onCustomizeProfile {
                    Button("Open profile") { dismiss(); open(profile) }
                }
                Spacer()
                if let reset {
                    Button("Reset") { dismiss(); reset() }.keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 300)
    }
}

struct NumberField: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    /// The smallest value above the range's lower bound, which then means unset: arrows and dragging skip the values
    /// between. A number typed there is left as it is.
    var smallest: Double?
    var unit = "pt"
    var slider = false
    var symbol = "arrow.left.and.right"
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            if slider {
                SteppedSlider(value: $value, in: range, step: step).labelsHidden().controlSize(.small).frame(width: 110)
                    .accessibilityLabel(title)
            }
            HStack(spacing: 0) {
                Image(systemName: symbol)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 20, height: 22)
                    .scrubbing(Scrub(value: $value, range: range, step: step, smallest: smallest))
                    .help("Drag to change. Hold Shift for steps of 10.")
                TextField(title, text: $text)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 34)
                    .focused($focused)
                    .onSubmit(commit)
                    .onKeyPress(.upArrow) { nudge(1) }
                    .onKeyPress(.downArrow) { nudge(-1) }
                    .labelsHidden()
                if !unit.isEmpty {
                    Text(unit).font(.caption).foregroundStyle(.tertiary).frame(minWidth: 14, alignment: .leading).padding(.leading, 3)
                }
            }
            .padding(.trailing, 7)
            .frame(height: 24)
            .background(SettingsPalette.field, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).pixelBorder(focused ? Color.accentColor : SettingsPalette.groupBorder,
                                                                     width: focused ? 2 : 1))
        }
        .onAppear { text = formatted(value) }
        .onChange(of: value) { if !focused { text = formatted(value) } }
        .onChange(of: focused) { if !focused { commit() } }
        .onChange(of: text) {
            if focused, let number = typedNumber, range.contains(number), number != value { value = number }
        }
    }

    private var typedNumber: Double? { Double(text.replacingOccurrences(of: ",", with: ".")) }

    private func commit() {
        guard let number = typedNumber else { text = formatted(value); return }
        let clamped = min(max(number, range.lowerBound), range.upperBound)
        if clamped != value { value = clamped }
        text = formatted(clamped)
    }

    private func nudge(_ direction: Double) -> KeyPress.Result {
        let moved = min(max(value + direction * step * (NSEvent.modifierFlags.contains(.shift) ? 10 : 1), range.lowerBound), range.upperBound)
        let next = range.stepped(moved, from: value, smallest: smallest)
        if next != value { value = next }
        text = formatted(next)
        return .handled
    }

    private func formatted(_ number: Double) -> String {
        number.formatted(.number.precision(.fractionLength(0...2)).grouping(.never))
    }
}

struct NumberDraft<Content: View>: View {
    @Binding var value: Double
    private let content: (Binding<Double>, @escaping () -> Void) -> Content
    @State private var draft: Double?

    init(value: Binding<Double>, @ViewBuilder content: @escaping (Binding<Double>) -> Content) {
        _value = value
        self.content = { binding, _ in content(binding) }
    }

    init(value: Binding<Double>, @ViewBuilder content: @escaping (Binding<Double>, _ discard: @escaping () -> Void) -> Content) {
        _value = value
        self.content = content
    }

    var body: some View {
        content(Binding(get: { draft ?? value }, set: { draft = $0 }), { draft = nil })
            .onChange(of: value) { draft = nil }
            .task(id: draft) {
                guard let draft else { return }
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                value = draft
                self.draft = nil
            }
            .onDisappear { if let draft { value = draft } }
    }
}

struct TextDraft<Content: View>: View {
    @Binding var text: String
    @ViewBuilder let content: (Binding<String>) -> Content
    @State private var draft: String?

    var body: some View {
        content(Binding(get: { draft ?? text }, set: { draft = $0 }))
            .task(id: draft) {
                guard let draft else { return }
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                text = draft
                self.draft = nil
            }
            .onDisappear { if let draft { text = draft } }
    }
}

/// A pop-up menu button that shows `selectedTitle`, as Settings' choice menus draw it.
struct SettingsMenu<Content: View>: View {
    let title: String
    let selectedTitle: String
    @ViewBuilder let content: Content

    var body: some View {
        Menu {
            content
        } label: {
            HStack(spacing: 7) {
                Text(selectedTitle).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
            }
            .font(.callout)
            .padding(.horizontal, 10)
            .frame(width: FillButton.sideWidth, height: 24)
            .background(SettingsPalette.control, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).pixelBorder(SettingsPalette.groupBorder))
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel(title)
        .accessibilityValue(selectedTitle)
    }
}

/// A green checkmark and a word, for something that needs nothing more.
struct SettingsCheck: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark").fontWeight(.bold)
            Text(text)
        }
        .font(.callout)
        .foregroundStyle(SettingsPalette.success)
    }
}

/// A search field with a button that clears it; Escape clears it too.
struct SettingsSearchField: View {
    @Binding var text: String
    let prompt: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium)).foregroundStyle(.tertiary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .focused($focused)
                .onExitCommand { text = "" }
            if !text.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { text = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                    .help("Clear the search")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(SettingsPalette.field, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).pixelBorder(focused ? Color.accentColor : SettingsPalette.groupBorder,
                                                               width: focused ? 2 : 1))
    }
}

struct SettingsPageTitle: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.system(size: 15, weight: .semibold))
    }
}

/// The bar above every page: its title, after the page it sits under if any, then what it edits and its actions on the
/// right.
struct SettingsPageHeader<Trailing: View>: View {
    let title: String
    let parent: (title: String, open: () -> Void)?
    @ViewBuilder let trailing: Trailing

    init(_ title: String, parent: (title: String, open: () -> Void)? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.parent = parent
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 12) {
            if let parent {
                HStack(spacing: 6) {
                    SettingsParentLink(title: parent.title, open: parent.open)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                    SettingsPageTitle(title)
                }
                .lineLimit(1)
            } else {
                SettingsPageTitle(title).lineLimit(1)
            }
            Spacer(minLength: 0)
            // The title truncates before the controls fall back to their narrower forms.
            trailing.layoutPriority(1)
        }
        .frame(minHeight: 28)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}

extension SettingsPageHeader where Trailing == EmptyView {
    init(_ title: String, parent: (title: String, open: () -> Void)? = nil) {
        self.init(title, parent: parent) { EmptyView() }
    }
}

/// The page a sub-page sits under, in its header: a click or ⌘[ goes back to it.
private struct SettingsParentLink: View {
    let title: String
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            Text(title).font(.system(size: 15, weight: .semibold))
        }
        .buttonStyle(.plain)
        .foregroundStyle(hovering ? .primary : .secondary)
        .onHover { hovering = $0 }
        .keyboardShortcut("[", modifiers: .command)
        .help("Back to \(title) (⌘[)")
    }
}

struct SettingsSegments<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(Value, String)]
    /// Before the options' titles.
    var symbols: [Value: String] = [:]
    var disabled: [Value] = []
    var stretches = true
    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 1) {
            ForEach(options, id: \.0) { option, title in
                let selected = option == selection
                Button { withAnimation(.snappy(duration: 0.2)) { selection = option } } label: {
                    HStack(spacing: 5) {
                        if let symbol = symbols[option] { Image(systemName: symbol).font(.system(size: 11)) }
                        Text(title)
                    }
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .padding(.horizontal, 11)
                    .frame(maxWidth: stretches ? .infinity : nil, minHeight: 20)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 5).fill(SettingsPalette.selectedSegment)
                                .shadow(color: .black.opacity(0.2), radius: 1, y: 1)
                                .matchedGeometryEffect(id: "selection", in: namespace)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(disabled.contains(option))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(SettingsPalette.control, in: RoundedRectangle(cornerRadius: 7))
    }
}

extension NSScroller {
    /// The width a scroll bar takes beside what it scrolls: none while it lies over it.
    static var room: CGFloat { preferredScrollerStyle == .legacy ? scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0 }
}

/// A page that scrolls, in a column at most `maxWidth` wide, whose width `content` gets. The column leaves the scroll bar's
/// place free at all times, so nothing moves when the bar shows or hides.
struct SettingsScrollView<Content: View>: View {
    var maxWidth: CGFloat = 720
    var margin: CGFloat = 24
    @ViewBuilder let content: (CGFloat) -> Content

    var body: some View {
        GeometryReader { proxy in
            let room = max(0, proxy.size.width - NSScroller.room)
            let width = max(0, min(room - 2 * margin, maxWidth))
            ScrollView {
                content(width)
                    .frame(width: width)
                    .frame(width: room)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

struct SettingsCallout<Trailing: View>: View {
    let systemImage: String
    let text: Text
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage).foregroundStyle(.secondary)
            text.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(SettingsPalette.group, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).pixelBorder(SettingsPalette.groupBorder))
    }
}

extension SettingsCallout where Trailing == EmptyView {
    init(systemImage: String, text: Text) {
        self.init(systemImage: systemImage, text: text) { EmptyView() }
    }
}

enum PackageOrigin: Equatable {
    case builtIn, included, store, listed, installed, local, saved, themeLink, barLink, retired, described
    /// A private package source, by its name.
    case privateSource(String)

    var title: String {
        switch self {
        case .builtIn: "Built-in"
        case .included: "Included"
        case .store: "Store"
        case .listed: "Listed in Store"
        case .installed: "Installed"
        case .local: "Folder"
        case .saved: "Saved by you"
        case .themeLink: "From a link"
        case .barLink: "Shared"
        case .retired: "Retired"
        case .described: "Described by you"
        case let .privateSource(name): name
        }
    }

    var symbol: String {
        switch self {
        case .builtIn, .included: "sparkle"
        case .store, .listed: "bag.fill"
        case .installed: "shippingbox.fill"
        case .local: "folder.fill"
        case .saved: "person.fill"
        case .themeLink: "link"
        case .barLink: "person.2.fill"
        case .retired: "archivebox.fill"
        case .described: "text.bubble.fill"
        case .privateSource: "lock.fill"
        }
    }

    var tint: Color {
        switch self {
        case .builtIn, .included, .installed, .local, .retired: .secondary
        case .store, .listed: .blue
        case .saved, .described: .purple
        case .themeLink, .barLink: .indigo
        case .privateSource: .accentColor
        }
    }

    /// Where an installed package came from, by its install record:
    /// - no record (installed before records existed): listed in the Store or just installed;
    /// - installed from no source: why, as the record says, else a folder;
    /// - a version installed from a folder under a source's ID: a folder;
    /// - a source that's no longer configured: its saved name, marked removed.
    static func installed(record: PackageInstallRecord?, version: String, listedInStore: Bool, sources: [PackageSource]) -> PackageOrigin {
        guard let record else { return listedInStore ? .listed : .installed }
        if record.isLocal {
            switch record.origin {
            case .saved?: return .saved
            case .themeLink?: return .themeLink
            case .barLink?: return .barLink
            case .retired?: return .retired
            case nil: return .local
            }
        }
        if record.isLocal(version: version) { return .local }
        if record.source == PackageSource.storeID { return .store }
        if let source = sources.first(where: { $0.id == record.source }) { return .privateSource(source.name) }
        return .privateSource("\(record.name ?? record.source) (removed)")
    }
}

struct PackageOriginBadge: View {
    /// `icon` keeps only the symbol, with the title as its tooltip, where the Store's wall has no room for the name.
    enum Style { case full, icon }

    let source: PackageOrigin
    /// Replaces the origin's title, as "StableBar Store" on Store cards.
    var title: String? = nil
    var style: Style = .full

    var body: some View {
        switch style {
        case .full: badge
        case .icon: badge.help(title ?? source.title).accessibilityElement(children: .ignore).accessibilityLabel(title ?? source.title)
        }
    }

    private var badge: some View {
        HStack(spacing: 3) {
            Image(systemName: source.symbol).font(.system(size: 8, weight: .bold))
            if style == .full { Text(title ?? source.title) }
        }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(source.tint)
            .padding(.horizontal, 6)
            .frame(height: 17)
            .background(background, in: RoundedRectangle(cornerRadius: 5))
            .fixedSize()
    }

    private var background: AnyShapeStyle {
        switch source {
        case .builtIn, .included, .installed, .local, .retired: AnyShapeStyle(SettingsPalette.control)
        case .store, .listed, .saved, .themeLink, .barLink, .described, .privateSource: AnyShapeStyle(source.tint.opacity(0.15))
        }
    }
}
