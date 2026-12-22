import SwiftUI

/// How large an item's picture is on the bar: its tile, and its popup open under it. A theme's picture is its bar with a
/// popup, in one piece.
struct StorePictureSize: Equatable {
    var tile: CGSize?
    var popup: CGSize?
}

/// How an item's picture is shown: how much its tile and its popup are scaled, and how much of the popup's height is seen.
struct StorePictureScale: Equatable {
    var tile: CGFloat
    var popup: CGFloat
    /// The room between the two.
    var gap: CGFloat
    /// A taller popup fades out at this height.
    var cap: CGFloat

    /// On the wall, in a column `width` wide.
    static func wall(_ size: StorePictureSize, width: CGFloat) -> StorePictureScale {
        let popup = min(1, width / (size.popup?.width ?? width))
        let height = (size.popup?.height ?? 0) * popup
        // One that's hardly taller is shown whole.
        return StorePictureScale(tile: min(1, width / (size.tile?.width ?? width)), popup: popup, gap: 8, cap: height > 384 ? 336 : height)
    }

    /// On a row of the list: only its tile, from under which its popup comes out as it comes forward.
    static func row(_ size: StorePictureSize) -> StorePictureScale {
        guard let tile = size.tile else { return wall(size, width: StoreRowPlate.size(size).width) }
        let plate = StoreRowPlate.size(size)
        let scale = min(1, (plate.width - 16) / tile.width, (plate.height - 8) / tile.height)
        return StorePictureScale(tile: scale, popup: min(1, tile.width * scale / (size.popup?.width ?? tile.width)), gap: 0, cap: 0)
    }

    /// In front of the wall: at its real size, or as large as `room` allows. A tile without a popup is shown twice as large.
    static func front(_ size: StorePictureSize, room: CGSize) -> StorePictureScale {
        guard let popup = size.popup else {
            let scale = min(2, room.width / size.tile!.width)
            return StorePictureScale(tile: scale, popup: 1, gap: 0, cap: 0)
        }
        let height = popup.height + (size.tile.map { $0.height + 8 } ?? 0)
        let scale = min(1, room.width / max(popup.width, size.tile?.width ?? 0), room.height / height)
        return StorePictureScale(tile: scale, popup: scale, gap: 8 * scale, cap: popup.height * scale)
    }

    /// Between this one, at 0, and `other`, at 1.
    func mixed(with other: StorePictureScale, by amount: CGFloat) -> StorePictureScale {
        func mix(_ from: CGFloat, _ to: CGFloat) -> CGFloat { from + (to - from) * amount }
        return StorePictureScale(tile: mix(tile, other.tile), popup: mix(popup, other.popup), gap: mix(gap, other.gap), cap: mix(cap, other.cap))
    }

    func shown(_ size: StorePictureSize) -> CGSize {
        let tile = size.tile.map { CGSize(width: $0.width * self.tile, height: $0.height * self.tile) }
        let popup = size.popup.map { CGSize(width: $0.width * self.popup, height: min(cap, $0.height * self.popup)) }
        return CGSize(width: max(tile?.width ?? 0, popup?.width ?? 0),
                      height: (tile?.height ?? 0) + (popup?.height ?? 0) + (tile != nil && popup != nil ? gap : 0))
    }
}

/// An item's picture as it was drawn, or a quiet plate in its place until it is.
struct StorePictureView: View {
    let picture: StorePictures.Picture
    let size: StorePictureSize
    let scale: StorePictureScale
    /// How far it's lifted off the wall, from 0 to 1, which its shadow shows.
    let lift: CGFloat

    var body: some View {
        VStack(spacing: scale.gap) {
            if let tile = size.tile { part(picture.images?.tile, size: tile, scale: scale.tile, radius: tile.height / 2) }
            if let popup = size.popup {
                let height = popup.height * scale.popup
                part(picture.images?.popup, size: popup, scale: scale.popup, radius: 12)
                    .background {
                        // A theme's bar sits on a desktop.
                        if size.tile == nil {
                            StageBackdrop()
                                .frame(width: popup.width, height: popup.height)
                                .scaleEffect(scale.popup)
                                .frame(width: popup.width * scale.popup, height: height)
                        }
                    }
                    .frame(height: min(scale.cap, height), alignment: .top)
                    // A popup's picture has its own corners.
                    .clipShape(RoundedRectangle(cornerRadius: size.tile == nil ? 12 : 0))
                    .mask {
                        let cut = min(1, max(0, height - scale.cap) / 40)
                        LinearGradient(stops: [.init(color: .black, location: 0.8), .init(color: .black.opacity(1 - cut), location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                    .background {
                        RoundedRectangle(cornerRadius: 12).fill(SettingsPalette.background)
                            .shadow(color: .black.opacity(0.35), radius: 28, y: 14)
                            .padding(6)
                            .opacity(lift)
                    }
            }
        }
    }

    private func part(_ image: CGImage?, size: CGSize, scale: CGFloat, radius: CGFloat) -> some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: CGFloat(image.width) / size.width).scaleEffect(scale)
                    .transition(.opacity.animation(.easeOut(duration: 0.2)))
            } else if self.size.tile != nil {
                RoundedRectangle(cornerRadius: radius * scale).fill(SettingsPalette.control)
            }
        }
        .frame(width: size.width * scale, height: size.height * scale)
    }
}

/// A card of the Store or the theme gallery: an item's picture on a stage, and under it its name, what `caption` puts beside that
/// and what it does. Its edge brightens under the pointer.
struct StoreCard<Caption: View>: View {
    let picture: StorePictures.Picture
    let name: String
    let detail: String?
    let width: CGFloat
    /// Stands for an item that didn't load.
    var fallbackSymbol: String?
    /// Whether its picture came forward and left the stage empty.
    var isAway = false
    var isSelected = false
    let hovering: Bool
    @ViewBuilder let caption: Caption

    static var radius: CGFloat { 16 }

    var body: some View {
        let size = picture.size!
        let inset = size.inset
        VStack(alignment: .leading, spacing: 0) {
            StorePictureView(picture: picture, size: size, scale: .wall(size, width: width - 2 * inset.width), lift: 0)
                .overlay {
                    if let fallbackSymbol {
                        Image(systemName: fallbackSymbol).font(.system(size: 28, weight: .light)).foregroundStyle(.white.opacity(0.7))
                    }
                }
                .opacity(isAway ? 0 : 1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, inset.height - 6)
                .background(SettingsPalette.stage, in: RoundedRectangle(cornerRadius: 12))
                .padding([.top, .horizontal], 6)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(name).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                    caption
                }
                .frame(height: 22)
                if let detail {
                    Text(detail).font(.system(size: 12.5)).foregroundStyle(.secondary)
                        // Themes line up in rows.
                        .lineLimit(2, reservesSpace: size.tile == nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(EdgeInsets(top: 8, leading: 14, bottom: 13, trailing: 14))
        }
        .frame(width: width, alignment: .leading)
        .background(SettingsPalette.group, in: RoundedRectangle(cornerRadius: Self.radius))
        .overlay {
            RoundedRectangle(cornerRadius: Self.radius)
                .pixelBorder(isSelected ? Color.accentColor : hovering ? Color(nsColor: .tertiaryLabelColor) : SettingsPalette.groupBorder,
                             width: isSelected ? 2 : 1)
        }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// A row of the Store's list: an item's tile on a small stage, its name and what it does, and at the end what `offer` puts there.
struct StoreRow<Marks: View, Offer: View>: View {
    let picture: StorePictures.Picture
    let name: String
    let detail: String?
    var fallbackSymbol: String?
    /// Whether its picture came forward and left the stage empty.
    let isAway: Bool
    let isSelected: Bool
    let hovering: Bool
    /// Beside its name.
    @ViewBuilder let marks: Marks
    @ViewBuilder let offer: Offer

    var body: some View {
        let size = picture.size!
        let plate = StoreRowPlate.size(size)
        HStack(spacing: 12) {
            StorePictureView(picture: picture, size: size, scale: .row(size), lift: 0)
                .overlay {
                    if let fallbackSymbol {
                        Image(systemName: fallbackSymbol).font(.system(size: 15, weight: .light)).foregroundStyle(.white.opacity(0.7))
                    }
                }
                .opacity(isAway ? 0 : 1)
                .frame(width: plate.width, height: plate.height)
                .background(SettingsPalette.stage, in: RoundedRectangle(cornerRadius: 8))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    marks
                }
                if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) { offer }.fixedSize()
        }
        .padding(.leading, StoreRowPlate.margin)
        .padding(.trailing, 14)
        .padding(.vertical, 8)
        .background(hovering ? SettingsPalette.control : .clear)
        .overlay {
            if isSelected { RoundedRectangle(cornerRadius: 8).pixelBorder(Color.accentColor, width: 2).padding(2) }
        }
    }
}

/// The stage of a row's picture.
enum StoreRowPlate {
    static let margin: CGFloat = 10

    static func size(_ picture: StorePictureSize) -> CGSize {
        picture.tile == nil ? CGSize(width: 88, height: 66) : CGSize(width: 116, height: 40)
    }
}

extension StorePictureSize {
    /// How far from a card's edges its picture is: a theme's fills the stage, and a widget has room around it, more without a popup.
    var inset: CGSize {
        tile == nil ? CGSize(width: 6, height: 6) : CGSize(width: 16, height: popup == nil ? 30 : 18)
    }
}

/// A widget as its picture shows it, from its sample: its tile cut out of the user's bar, and its popup.
@MainActor
struct StoreWidgetScene {
    private let store: BarStore
    private let sample: WidgetSample
    private let data: PackagePreviewData
    private let scheme: ColorScheme

    /// `state` is the index of the state of the package's sample.
    init(data: PackagePreviewData, symbol: String, state: Int, look: Configuration, scheme: ColorScheme) {
        let widget = data.widgets.first.map {
            WidgetSample($0, symbol: symbol, popups: data.popups, providers: data.providers, outputs: data.sample?.states[state].outputs ?? [:])
        }
        (sample, store) = StoreStage.stage(widget, symbol: symbol, data: data, look: look) { [$0] }
        self.data = data
        self.scheme = scheme
    }

    var tile: some View {
        let configuration = store.configuration!
        let bar = configuration.bar
        // The bar on either side of it, as far as the next widget's half.
        return drawn(BarUnitView(unit: BarUnit.make(widgets: configuration.widgets, groups: configuration.groups)[0], config: configuration,
                                 store: store, display: StoreStage.display.id)
            .frame(height: bar.height - 2 * bar.verticalMargin)
            .fixedSize()
            .padding(.horizontal, bar.spacing / 2)
            .modifier(BarSurface(store: store, settings: bar, kind: ScreenKind(StoreStage.display)))
            // A see-through bar that keeps one appearance has text that a window in the other one would hide.
            .background(barScheme == scheme ? .clear : SettingsPalette.background)
            .clipShape(RoundedRectangle(cornerRadius: max(8, bar.style.resolved(for: StyleStates()).cornerRadius ?? 0)))
            .environment(\.backdrop, bar.textFollowsBackground ? (scheme == .dark ? 0x000000ff : 0xffffffff) : nil))
    }

    /// Nil for a widget without a popup, and for one whose package shows it on the bar.
    var popup: (some View)? {
        (data.sample?.focus == .bar ? nil : sample.popup).map { popup in
            let look = store.configuration!
            let style = popup.baseStyle(widget: sample.widget, defaults: look.popupDefaults.popupStyle(over: look.defaults))
            let shape = RoundedRectangle(cornerRadius: WidgetAppearance(style, defaults: WidgetStyle()).cornerRadius)
            return drawn(OpenedPopup(popup: popup, widget: sample.widget, store: store)
                .background(SettingsPalette.background, in: shape)
                // A light popup hardly stands out from a light window without the shadow it has over a desktop.
                .overlay(shape.pixelBorder(SettingsPalette.groupBorder)))
        }
    }

    private var barScheme: ColorScheme { store.configuration!.bar.colorScheme(menuBar: scheme, system: scheme) }

    private func drawn(_ content: some View) -> some View {
        content
            .environment(\.colorScheme, barScheme)
            .environment(\.screenKind, ScreenKind(StoreStage.display))
            .environment(\.imageFolders, [data.directory, Bundle.main.resourceURL].compactMap { $0 })
            .environment(\.glassBackdrop, .clear)
            .storeSamples(scheme)
    }
}

/// A theme as its picture shows it: a piece of its bar with the System popup open, over whatever is behind it.
struct StoreThemeScene: View {
    static let size = CGSize(width: 480, height: 360)

    let theme: ThemePreview
    let scheme: ColorScheme

    var body: some View {
        ThemeScene(theme: theme, scheme: scheme)
            .frame(width: Self.size.width, height: Self.size.height)
            .storeSamples(scheme)
            .environment(\.glassBackdrop, .clear)
    }
}

extension GlassBackdrop {
    /// Glass with nothing to blur, as an image can't hold what the window server draws.
    static let clear = GlassBackdrop(image: NSImage(size: NSSize(width: 1, height: 1)), size: .zero)
}
