import SwiftUI

/// An item of the wall in front of it, at real size: its picture comes forward from its place as the wall dims, and goes back
/// there. Once it has arrived, the live widget takes the picture's place. Beside it is what it does and what you can do with it.
struct StoreShowcase<Status: View, Actions: View>: View {
    let entry: StoreWallEntry
    let look: Configuration
    let style: StorePictures.Style
    let layout: StoreLayout
    /// The part of the wall in sight, in the coordinates of the picture's frame.
    let visible: CGRect
    let returning: Bool
    /// Whether the last step went on to a later item, which comes in from the right.
    let movedForward: Bool
    let canStep: (Int) -> Bool
    let step: (Int) -> Void
    let close: () -> Void
    let settled: () -> Void
    @ViewBuilder let status: Status
    @ViewBuilder let actions: Actions
    /// How far the item has come forward: 0 in its place on the wall, 1 in front.
    @State private var progress: CGFloat = 0
    /// The item that holds still in front, so its live widget can take over.
    @State private var arrived: String?
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                // The wall is gone before there's something to read over it, and stays in sight only around the edges.
                EllipticalGradient(stops: [.init(color: SettingsPalette.background, location: 0.64),
                                           .init(color: SettingsPalette.background.opacity(0.75), location: 1)], endRadiusFraction: 0.7)
                    .opacity(Double(progress) * 1.5)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: close)
                    .accessibilityHidden(true)
                StoreShowcaseItem(entry: entry, look: look, style: style, layout: layout, progress: progress,
                                  arrived: arrived == entry.id && !returning,
                                  home: entry.picture.place?.offsetBy(dx: -visible.minX, dy: -visible.minY),
                                  room: proxy.size, status: status, actions: actions)
                    .id(entry.id)
                    .transition(slide)
                    // One on its way out would go behind the dimmed wall.
                    .zIndex(1)
                HStack {
                    arrow("chevron.left", -1)
                    Spacer()
                    arrow("chevron.right", 1)
                }
                .padding(.horizontal, proxy.size.width < 760 ? 12 : 24)
                .opacity(progress)
                .zIndex(1)
            }
            .animation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.3), value: entry.id)
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onKeyPress(.space) { close(); return .handled }
        .background { Button("", action: close).keyboardShortcut(.cancelAction).hidden() }
        // A click goes to the wall as soon as the item is on its way back.
        .allowsHitTesting(!returning)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, close)
        .onAppear {
            focused = true
            move()
        }
        .onChange(of: returning) { move() }
        .onChange(of: entry.id) { AccessibilityNotification.Announcement(entry.item.name).post() }
        .task(id: entry.id) {
            // Building the live widget takes a few frames, which the item's way here can't spare.
            try? await Task.sleep(for: .milliseconds(450))
            if !Task.isCancelled { arrived = entry.id }
        }
    }

    /// Springs towards the front or the wall, from wherever the item is.
    private func move() {
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.42, bounce: 0.14)) {
            progress = returning ? 0 : 1
        } completion: {
            if returning { settled() }
        }
    }

    /// The next item comes in from the side the arrow points to, once the last one has gone.
    private var slide: AnyTransition {
        let distance: CGFloat = reduceMotion ? 0 : movedForward ? 36 : -36
        return .asymmetric(insertion: .offset(x: distance).combined(with: .opacity).animation(.snappy(duration: 0.3).delay(0.1)),
                           removal: .offset(x: -distance).combined(with: .opacity).animation(.easeOut(duration: 0.1)))
    }

    private func arrow(_ symbol: String, _ offset: Int) -> some View {
        Button { step(offset) } label: {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
                .frame(width: 34, height: 34)
                .background(SettingsPalette.group, in: Circle())
                .overlay(Circle().pixelBorder(SettingsPalette.groupBorder))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!canStep(offset))
        .opacity(canStep(offset) ? 1 : 0.3)
        .help(offset < 0 ? "The one before (←)" : "The next one (→)")
        .accessibilityLabel(offset < 0 ? "Previous" : "Next")
    }
}

/// The item in front, `progress` of the way from its `home` on the wall.
private struct StoreShowcaseItem<Status: View, Actions: View>: View, Animatable {
    let entry: StoreWallEntry
    let look: Configuration
    let style: StorePictures.Style
    let layout: StoreLayout
    var progress: CGFloat
    let arrived: Bool
    /// The place of its card or row.
    let home: CGRect?
    let room: CGSize
    let status: Status
    let actions: Actions
    @State private var chosenState = 0
    /// The live widget's size, which its states change.
    @State private var live = StorePictureSize()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    private var states: [PackageSample.State] {
        if case let .widgets(data, _) = entry.content { data.sample?.states ?? [] } else { [] }
    }

    /// The state of the package's sample shown. An update can leave it fewer than there were.
    private var state: Int { min(chosenState, max(0, states.count - 1)) }

    var body: some View {
        let drawn = entry.picture.size!
        // A tile alone is shown larger than it is, where only its picture is sharp.
        let isLive = arrived && entry.isDrawable && (state != 0 || drawn.popup != nil)
        let size = isLive && live.tile != nil ? live : drawn
        // A theme's bar is wide, so its name goes under it.
        let isTheme = size.tile == nil
        let margin: CGFloat = room.width < 760 ? 58 : 82
        let gap: CGFloat = isTheme ? 24 : 40
        let text: CGFloat = room.width < 760 ? 230 : 290
        let front = StorePictureScale.front(size, room: isTheme ? CGSize(width: room.width - 2 * margin, height: room.height - 220)
                                            : CGSize(width: room.width - 2 * margin - gap - text, height: room.height - 56))
        let shown = front.shown(size)
        let left = isTheme ? (room.width - shown.width) / 2 : (room.width - shown.width - gap - text) / 2
        let top = isTheme ? (room.height - shown.height - gap - 130) / 2 : (room.height - shown.height) / 2
        let home = home.map { layout.home(of: size, in: $0) }
        let wall = home?.scale ?? front
        let moves = home != nil && !reduceMotion
        let scale = moves ? wall.mixed(with: front, by: progress) : front
        // The middle of its top edge.
        var place = CGPoint(x: left + shown.width / 2, y: top)
        if moves, let home {
            place = CGPoint(x: home.top.x + (place.x - home.top.x) * progress, y: home.top.y + (top - home.top.y) * progress)
        }
        let current = scale.shown(size)
        return ZStack(alignment: .topLeading) {
            // It moves along with the picture, which never covers it.
            info(isTheme: isTheme)
                .frame(width: isTheme ? shown.width : text, alignment: .leading)
                .frame(height: isTheme ? nil : room.height)
                .offset(x: isTheme ? place.x - current.width / 2 : place.x + current.width / 2 + gap,
                        y: isTheme ? place.y + current.height + gap : 0)
                .opacity(Double(progress) * 3 - 2)
            StorePictureView(picture: entry.picture, size: drawn, scale: scale, lift: progress)
                .opacity(isLive && state != 0 ? 0 : 1)
                .overlay(alignment: .top) {
                    if isLive {
                        StoreLiveWidget(id: entry.id, content: entry.content, version: entry.version, state: state, look: look,
                                        style: style, size: $live)
                            .equatable()
                            .fixedSize()
                            .scaleEffect(size.popup == nil ? front.tile : front.popup, anchor: .top)
                            .frame(height: 0, alignment: .top)
                            // The picture under it only shows the first state. It stays until the widget has loaded its images.
                            .transition(.asymmetric(insertion: .opacity.animation(.linear(duration: 0.01).delay(0.15)),
                                                    removal: state == 0 ? .identity : .opacity.animation(.easeOut(duration: 0.1))))
                    }
                }
                .frame(width: 0, height: 0, alignment: .top)
                .offset(x: place.x, y: place.y)
                .opacity(moves ? 1 : Double(progress))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .frame(width: room.width, height: room.height, alignment: .topLeading)
    }

    private func info(isTheme: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(entry.item.name).font(.system(size: 24, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            status.padding(.top, 3)
            if let description = entry.item.description {
                Text(description).font(.system(size: 13.5)).lineSpacing(3).foregroundStyle(.primary.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, isTheme ? 8 : 14)
            }
            if states.count > 1 {
                StagePicker(titles: states.map { $0.name! }, label: "Sample", selection: Binding { state } set: { index in
                    withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .snappy) { chosenState = index }
                })
                .padding(.top, 16)
            }
            actions.padding(.top, isTheme ? 14 : 20)
        }
    }
}

/// The widget the picture was drawn from, live, in one state of its sample. Drawn again only for another state or look.
private struct StoreLiveWidget: View, Equatable {
    let id: String
    let content: StoreStage.Content
    let version: String
    let state: Int
    let look: Configuration
    let style: StorePictures.Style
    @Binding var size: StorePictureSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func == (one: Self, other: Self) -> Bool {
        one.id == other.id && one.version == other.version && one.state == other.state && one.style == other.style
    }

    var body: some View {
        switch content {
        case let .widgets(data, symbol):
            let scene = StoreWidgetScene(data: data, symbol: symbol, state: state, look: look, scheme: style.scheme)
            VStack(spacing: 8) {
                scene.tile.onGeometryChange(for: CGSize.self) { $0.size } action: { tile in animated { size.tile = tile } }
                if let popup = scene.popup {
                    popup.onGeometryChange(for: CGSize.self) { $0.size } action: { popup in animated { size.popup = popup } }
                }
            }
            .onChange(of: scene.popup == nil) { _, isGone in if isGone { animated { size.popup = nil } } }
        case let .theme(theme):
            StoreThemeScene(theme: theme, scheme: style.scheme)
                .background { StageBackdrop() }
                .clipShape(RoundedRectangle(cornerRadius: 12))
        case .loading, .unavailable:
            EmptyView()
        }
    }

    /// The widget reports the size it's on its way to, so what's around it moves along.
    private func animated(_ change: () -> Void) { withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .snappy, change) }
}
